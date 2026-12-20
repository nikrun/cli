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
  nik.paths, nik.lsp.analysis, nik.lsp.lexer, nik.lsp.params, nik.protocol.rpc.uri, nik.protocol.rpc.utf16;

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

{ Adds one formal parameter per name of a group read from text. }
procedure AppendParsedParamGroup(var Params: TPasFormalParamArray; const GroupText: string);
var
  Group: TParameterGroup;
  I, N: Integer;
begin
  Group := ParseParameterGroup(GroupText);
  for I := 0 to High(Group.Names) do
  begin
    N := Length(Params);
    SetLength(Params, N + 1);
    Params[N] := Default(TPasFormalParam);
    Params[N].Name := Group.Names[I];
    Params[N].NameLower := LowerCase(Group.Names[I]);
    Params[N].PassMode := Group.PassMode;
    Params[N].TypeText := Group.TypeText;
    Params[N].TypeLower := LowerCase(Group.TypeText);
    Params[N].HasDefault := Group.HasDefault;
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
        Parts := SplitParameterGroups(RawParams);
        for I := 0 to High(Parts) do
          AppendParsedParamGroup(Cand.Params, Parts[I]);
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
          AppendParsedParamGroup(Cand.Params, RawParams);
          while MinReq < Length(Cand.Params) do
          begin
            Cand.Params[MinReq].HasDefault := True;
            Inc(MinReq);
          end;
        end
        else
          AppendParsedParamGroup(Cand.Params, RawParams);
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


type
  { The inlay hints of one document within a range of it, by the producers below; each adds what it finds
    with AddHint. }
  TInlayHintBuilder = class(TPascalDocumentAnalysis)
  private
    FRange: TLspRange;
    FSettings: TNikInlayHintSettings;
    FBodySpans: TBodySpanArray;
    FHints: TLspInlayHintArray;
    FHintCount, FHintCap: Integer;
    FStartMs: QWord;
    procedure AddHint(const Hint: TLspInlayHint);
    { Adds `// Title` behind the end that closes at EndByte, and behind a ';' right after it, of the block
      that starts at StartByte: when the block spans at least BlockEndingMinLines lines, its end lies in the
      range and nothing follows on that line. }
    procedure AddBlockEndHint(StartByte, EndByte: Integer; const Title: string);
    function LineHasTrailingCommentAfter(Line0, ByteAfterTokenInDoc: Integer): Boolean;
    function LineHasTrailingContentAfter(Line0, ByteAfterTokenInDoc: Integer): Boolean;
    procedure CollectEndIfHints;
    procedure CollectProcEndHints(FirstNode: TCodeTreeNode);
    procedure CollectControlFlowEndHints;
    procedure CollectTypeEndHints(FirstNode: TCodeTreeNode);
    procedure CollectEnumAndConstHints(FirstNode: TCodeTreeNode);
    procedure CollectBodyIntervals(FirstNode: TCodeTreeNode);
    procedure ScanCallSites;
  public
    constructor Create(const Range: TLspRange; const Settings: TNikInlayHintSettings);
    { The hints of the loaded document, sorted by position. }
    function Build: TLspInlayHintArray;
  end;

{$push}{$warn 6018 off}
constructor TInlayHintBuilder.Create(const Range: TLspRange; const Settings: TNikInlayHintSettings);
begin
  inherited Create;
  FRange := Range;
  FSettings := Settings;
end;

procedure TInlayHintBuilder.AddHint(const Hint: TLspInlayHint);
begin
  if not PosInLspRange(Hint.Position, FRange) then
    Exit;
  if FHintCount >= FHintCap then
  begin
    if FHintCap = 0 then
      FHintCap := 32
    else
      FHintCap := FHintCap * 2;
    SetLength(FHints, FHintCap);
  end;
  FHints[FHintCount] := Hint;
  Inc(FHintCount);
end;

procedure TInlayHintBuilder.AddBlockEndHint(StartByte, EndByte: Integer; const Title: string);
var
  AfterSemiByte, MinLines: Integer;
  StartPos, EndPos: TLspPosition;
  Hint: TLspInlayHint;
begin
  if Title = '' then
    Exit;
  AfterSemiByte := EndByte;
  if (AfterSemiByte <= 1) or (Source[AfterSemiByte - 1] <> ';') then
  begin
    while (AfterSemiByte <= Length(Source)) and IsSpaceOrTab(Source[AfterSemiByte]) do
      Inc(AfterSemiByte);
    if (AfterSemiByte <= Length(Source)) and (Source[AfterSemiByte] = ';') then
      Inc(AfterSemiByte)
    else
      AfterSemiByte := EndByte;
  end;

  MinLines := FSettings.BlockEndingMinLines;
  if MinLines < 1 then
    MinLines := 1;
  StartPos := Document.ByteIndexToPosition(StartByte);
  EndPos := Document.ByteIndexToPosition(AfterSemiByte);
  if (EndPos.Line - StartPos.Line + 1 < MinLines) or
     (not LineSpanOverlapsRange(EndPos.Line, EndPos.Line, FRange)) or
     LineHasTrailingContentAfter(EndPos.Line, AfterSemiByte) then
    Exit;

  Hint := Default(TLspInlayHint);
  Hint.Position := EndPos;
  Hint.Kind := lihkUnspecified;
  Hint.PaddingLeft := True;
  SetLength(Hint.LabelParts, 1);
  Hint.LabelParts[0].Value := '// ' + Title;
  Hint.LabelParts[0].TooltipMarkdown := 'Jump to `' + Title + '`';
  Hint.LabelParts[0].HasLocation := True;
  Hint.LabelParts[0].Location := TLspLocation.Create(
    Uri,
    TLspRange.SingleLine(StartPos.Line, StartPos.Character, StartPos.Character)
  );
  AddHint(Hint);
end;

function TInlayHintBuilder.LineHasTrailingCommentAfter(Line0, ByteAfterTokenInDoc: Integer): Boolean;
var
  LineText: string;
  LinePos: TLspPosition;
  RelCol, P, Len: Integer;
begin
  Result := False;
  if (Line0 < 0) or (Line0 >= Document.LineCount) then
    Exit;
  LineText := Document.GetLineText(Line0);
  Len := Length(LineText);
  LinePos := Document.ByteIndexToPosition(ByteAfterTokenInDoc);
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

function TInlayHintBuilder.LineHasTrailingContentAfter(Line0, ByteAfterTokenInDoc: Integer): Boolean;
var
  LineText: string;
  LinePos: TLspPosition;
  RelCol, P, Len: Integer;
begin
  Result := False;
  if (Line0 < 0) or (Line0 >= Document.LineCount) then
    Exit;
  LineText := Document.GetLineText(Line0);
  Len := Length(LineText);
  LinePos := Document.ByteIndexToPosition(ByteAfterTokenInDoc);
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

{ Producer 1a: $ENDIF / $IFEND condition hints }

procedure TInlayHintBuilder.CollectEndIfHints;
var
  Stack: array of TCondDirectiveFrame;
  StackCount, StackCap, I, Len, Line0, CloseEnd: Integer;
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
  IsOpen, IsClose, IsDirective, Terminated: Boolean;
  Opener: Char;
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
      // a string never spans a line break, so the line count stays
      I := StringLiteralEnd(Source, I, Len);
      Continue;
    end;

    if IsCommentStart(Source, I, Len) then
    begin
      // The comment ends where the compiler ends it (with NestedComments both { } and (* *) nest)
      Opener := Source[I];
      if Opener = '{' then
        BodyStart := I + 2
      else
        BodyStart := I + 3;
      IsDirective := (Opener <> '/') and (BodyStart - 1 <= Len) and (Source[BodyStart - 1] = '$');
      CloseEnd := FindCommentEnd(Source, I, NestedComments);
      while I < CloseEnd do
        AdvanceIdx;
      if not IsDirective then
        Continue;
      if Opener = '{' then
      begin
        BodyEnd := CloseEnd - 2;
        Terminated := (BodyEnd >= BodyStart - 1) and (Source[CloseEnd - 1] = '}');
      end
      else
      begin
        BodyEnd := CloseEnd - 3;
        Terminated := (BodyEnd >= BodyStart - 1) and (Source[CloseEnd - 2] = '*') and
          (Source[CloseEnd - 1] = ')');
      end;
      if not Terminated then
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
             LineSpanOverlapsRange(EndLine0, EndLine0, FRange) and
             (not LineHasTrailingCommentAfter(EndLine0, CloseEnd)) then
          begin
            LabelText := TopFrame.CondLabel;
            if Length(LabelText) > INLAY_MAX_COND_LABEL_LEN then
              LabelText := Copy(LabelText, 1, INLAY_MAX_COND_LABEL_LEN - 3) + '...';
            Hint := Default(TLspInlayHint);
            Hint.Position := Document.ByteIndexToPosition(CloseEnd);
            Hint.LabelText := '// ' + LabelText;
            Hint.Kind := lihkUnspecified;
            Hint.PaddingLeft := True;
            AddHint(Hint);
          end;
        end;
      end;
      Continue;
    end;

    AdvanceIdx;
  end;
end;

{ Producer 1b: Long procedure/function/method `end;` hints }

procedure TInlayHintBuilder.CollectProcEndHints(FirstNode: TCodeTreeNode);
var
  Node, Child, BeginNode: TCodeTreeNode;
  ProcStartByte, ProcEndByte, BeginStartByte, BeginEndByte: Integer;
begin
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
        AddBlockEndHint(ProcStartByte, BeginEndByte, Trim(Tool.ExtractProcName(Node, [])));

      CollectProcEndHints(Node.FirstChild);
    end
    else if Node.Desc in [ctnProgram, ctnUnit, ctnLibrary, ctnPackage,
                          ctnInterface, ctnImplementation, ctnBeginBlock] then
      CollectProcEndHints(Node.FirstChild);

    Node := Node.NextBrother;
  end;
end;

{ Producer 1c: Control-flow `end` / `end;` hints inside body spans }

type
  { The ends of the control-flow blocks in the statement bodies of one document, read token by token: a
    stack of the open blocks, the header (if, while, for, with, on, case) whose expression runs up to its
    then, do or of, and the label the block of a following begin takes over. }
  TControlFlowEndScanner = class
  private
    FBuilder: TInlayHintBuilder;
    FSource: string;
    FPos, FLimit: Integer;
    FPrevWasDot: Boolean;
    FStack: array of TControlBlockFrame;
    FStackCount: Integer;
    { The block a following begin opens: after the then or do of a header, or after an else. }
    FPendingReady, FPendingIsElse: Boolean;
    FPendingStartByte: Integer;
    FPendingLabel: string;
    { The header whose expression is being read; FHeaderFrame is the case frame it labels, or -1. }
    FHeaderActive: Boolean;
    FHeaderKind: TControlHeaderKind;
    FHeaderPrefix: string;
    FHeaderStartByte, FHeaderExprStart, FHeaderParenDepth, FHeaderBracketDepth, FHeaderFrame: Integer;
    function TopIsKind(Kind: TControlBlockKind): Boolean;
    procedure PushFrame(Kind: TControlBlockKind; StartByte: Integer; const Title: string; IsRoot: Boolean);
    { Closes the innermost block at the end that stops before EndByte. }
    procedure PopFrame(EndByte: Integer);
    procedure ClearPending;
    procedure StartHeader(Kind: TControlHeaderKind; const Prefix: string;
      StartByte, ExprStart, Frame: Integer);
    function AtIdentifier: Boolean;
    { Reads the identifier at FPos; IsPlain when it is neither escaped with '&' nor follows a dot. }
    procedure ReadIdentifier(out TokStart, TokEnd: Integer; out IsPlain: Boolean);
    procedure SkipDot;
    procedure TrackHeaderBracket;
    { Reads Keyword within the active header: its then, do or of ends the header and labels the block, a
      statement keyword ends a header without one. False when Keyword is still to be handled. }
    function FinishHeader(const Keyword: string; TokStart: Integer): Boolean;
    procedure HandleKeyword(const Keyword: string; TokStart, TokEnd: Integer; IsBeginBlock: Boolean);
    { One step inside an asm block, which only its end closes. }
    procedure StepInAsm;
    procedure StepInCode(IsBeginBlock: Boolean);
    procedure ScanSpan(const Span: TBodySpan);
  public
    constructor Create(Builder: TInlayHintBuilder);
    procedure Scan(const Spans: TBodySpanArray);
  end;

constructor TControlFlowEndScanner.Create(Builder: TInlayHintBuilder);
begin
  inherited Create;
  FBuilder := Builder;
  FSource := Builder.Source;
end;

function TControlFlowEndScanner.TopIsKind(Kind: TControlBlockKind): Boolean;
begin
  Result := (FStackCount > 0) and (FStack[FStackCount - 1].Kind = Kind);
end;

procedure TControlFlowEndScanner.PushFrame(Kind: TControlBlockKind; StartByte: Integer; const Title: string;
  IsRoot: Boolean);
begin
  if FStackCount >= Length(FStack) then
    SetLength(FStack, FStackCount * 2 + 16);
  FStack[FStackCount].Kind := Kind;
  FStack[FStackCount].StartByte := StartByte;
  FStack[FStackCount].LabelText := Title;
  FStack[FStackCount].IsRoot := IsRoot;
  FStack[FStackCount].InExcept := False;
  Inc(FStackCount);
end;

procedure TControlFlowEndScanner.PopFrame(EndByte: Integer);
begin
  Dec(FStackCount);
  if not FStack[FStackCount].IsRoot then
    FBuilder.AddBlockEndHint(FStack[FStackCount].StartByte, EndByte, FStack[FStackCount].LabelText);
end;

procedure TControlFlowEndScanner.ClearPending;
begin
  FPendingReady := False;
  FPendingIsElse := False;
end;

procedure TControlFlowEndScanner.StartHeader(Kind: TControlHeaderKind; const Prefix: string;
  StartByte, ExprStart, Frame: Integer);
begin
  FHeaderActive := True;
  FHeaderKind := Kind;
  FHeaderPrefix := Prefix;
  FHeaderStartByte := StartByte;
  FHeaderExprStart := ExprStart;
  FHeaderParenDepth := 0;
  FHeaderBracketDepth := 0;
  FHeaderFrame := Frame;
end;

function TControlFlowEndScanner.AtIdentifier: Boolean;
begin
  Result := IsPascalIdentStart(FSource[FPos]) or
    ((FSource[FPos] = '&') and (FPos < FLimit) and IsPascalIdentStart(FSource[FPos + 1]));
end;

procedure TControlFlowEndScanner.ReadIdentifier(out TokStart, TokEnd: Integer; out IsPlain: Boolean);
var
  IsEscaped: Boolean;
begin
  TokStart := FPos;
  IsEscaped := FSource[FPos] = '&';
  if IsEscaped then
    Inc(FPos);
  while (FPos <= FLimit) and IsPascalIdentChar(FSource[FPos]) do
    Inc(FPos);
  TokEnd := FPos;
  IsPlain := (not IsEscaped) and (not FPrevWasDot);
  FPrevWasDot := False;
end;

procedure TControlFlowEndScanner.SkipDot;
begin
  if (FPos < FLimit) and (FSource[FPos + 1] = '.') then
  begin
    Inc(FPos, 2);
    FPrevWasDot := False;
  end
  else
  begin
    Inc(FPos);
    FPrevWasDot := True;
  end;
end;

procedure TControlFlowEndScanner.TrackHeaderBracket;
begin
  if FSource[FPos] = '(' then
    Inc(FHeaderParenDepth)
  else if (FSource[FPos] = ')') and (FHeaderParenDepth > 0) then
    Dec(FHeaderParenDepth)
  else if FSource[FPos] = '[' then
    Inc(FHeaderBracketDepth)
  else if (FSource[FPos] = ']') and (FHeaderBracketDepth > 0) then
    Dec(FHeaderBracketDepth);
end;

function TControlFlowEndScanner.FinishHeader(const Keyword: string; TokStart: Integer): Boolean;
var
  Expression: string;
begin
  Result := True;
  if (FHeaderParenDepth > 0) or (FHeaderBracketDepth > 0) then
    Exit;
  Expression := Copy(FSource, FHeaderExprStart, TokStart - FHeaderExprStart);
  if ((FHeaderKind = chkIf) and (Keyword = 'then')) or
     ((FHeaderKind in [chkWhile, chkFor, chkWith, chkOn]) and (Keyword = 'do')) then
  begin
    FPendingLabel := FormatBlockHeaderLabel(FHeaderPrefix, Expression);
    FPendingStartByte := FHeaderStartByte;
    FPendingReady := True;
    FPendingIsElse := False;
    FHeaderActive := False;
  end
  else if (FHeaderKind = chkCase) and (Keyword = 'of') then
  begin
    if (FHeaderFrame >= 0) and (FHeaderFrame < FStackCount) then
      FStack[FHeaderFrame].LabelText := FormatBlockHeaderLabel('case', Expression);
    FHeaderActive := False;
  end
  else if (Keyword = 'begin') or (Keyword = 'end') or (Keyword = 'finally') or (Keyword = 'except') or
          (Keyword = 'else') or (Keyword = 'until') then
  begin
    FHeaderActive := False;
    Result := False;
  end;
end;

procedure TControlFlowEndScanner.HandleKeyword(const Keyword: string; TokStart, TokEnd: Integer;
  IsBeginBlock: Boolean);
begin
  if Keyword = 'else' then
  begin
    FPendingReady := True;
    FPendingIsElse := True;
    FPendingStartByte := TokStart;
    FPendingLabel := 'else';
    Exit;
  end;

  if Keyword = 'begin' then
  begin
    if (FStackCount = 0) and IsBeginBlock then
      PushFrame(cbkBegin, TokStart, '', True)
    else if FPendingReady then
      PushFrame(cbkBegin, FPendingStartByte, FPendingLabel, False)
    else
      PushFrame(cbkBegin, TokStart, '', False);
  end
  else if Keyword = 'end' then
  begin
    if FStackCount > 0 then
      PopFrame(TokEnd);
  end
  else if Keyword = 'if' then
  begin
    if FPendingReady and FPendingIsElse then
      StartHeader(chkIf, 'else if', FPendingStartByte, TokEnd, -1)
    else
      StartHeader(chkIf, 'if', TokStart, TokEnd, -1);
  end
  else if Keyword = 'while' then
    StartHeader(chkWhile, 'while', TokStart, TokEnd, -1)
  else if Keyword = 'for' then
    StartHeader(chkFor, 'for', TokStart, TokEnd, -1)
  else if Keyword = 'with' then
    StartHeader(chkWith, 'with', TokStart, TokEnd, -1)
  else if Keyword = 'on' then
  begin
    if TopIsKind(cbkTry) and FStack[FStackCount - 1].InExcept then
      StartHeader(chkOn, 'on', TokStart, TokEnd, -1);
  end
  else if Keyword = 'case' then
  begin
    PushFrame(cbkCase, TokStart, 'case', False);
    StartHeader(chkCase, 'case', TokStart, TokEnd, FStackCount - 1);
  end
  else if Keyword = 'try' then
    PushFrame(cbkTry, TokStart, 'try', False)
  else if (Keyword = 'except') or (Keyword = 'finally') then
  begin
    if TopIsKind(cbkTry) then
      FStack[FStackCount - 1].InExcept := Keyword = 'except';
  end
  else if Keyword = 'asm' then
    PushFrame(cbkAsm, TokStart, 'asm', False);
  ClearPending;
end;

procedure TControlFlowEndScanner.StepInAsm;
var
  TokStart, TokEnd: Integer;
  IsPlain: Boolean;
begin
  if FSource[FPos] = '.' then
    SkipDot
  else if AtIdentifier then
  begin
    ReadIdentifier(TokStart, TokEnd, IsPlain);
    if IsPlain and (LowerCase(Copy(FSource, TokStart, TokEnd - TokStart)) = 'end') then
      PopFrame(TokEnd);
  end
  else
  begin
    if not (FSource[FPos] in [' ', #9, #13, #10]) then
      FPrevWasDot := False;
    Inc(FPos);
  end;
end;

procedure TControlFlowEndScanner.StepInCode(IsBeginBlock: Boolean);
var
  TokStart, TokEnd: Integer;
  IsPlain: Boolean;
  Keyword: string;
begin
  if FHeaderActive then
    TrackHeaderBracket;

  if FSource[FPos] = '.' then
  begin
    SkipDot;
    if not FHeaderActive then
      ClearPending;
  end
  else if FSource[FPos] = ';' then
  begin
    FPrevWasDot := False;
    if FHeaderActive and (FHeaderParenDepth = 0) and (FHeaderBracketDepth = 0) then
      FHeaderActive := False;
    ClearPending;
    Inc(FPos);
  end
  else if AtIdentifier then
  begin
    ReadIdentifier(TokStart, TokEnd, IsPlain);
    if not IsPlain then
    begin
      if not FHeaderActive then
        ClearPending;
      Exit;
    end;
    Keyword := LowerCase(Copy(FSource, TokStart, TokEnd - TokStart));
    if FHeaderActive and FinishHeader(Keyword, TokStart) then
      Exit;
    HandleKeyword(Keyword, TokStart, TokEnd, IsBeginBlock);
  end
  else
  begin
    if not (FSource[FPos] in [' ', #9, #13, #10]) then
    begin
      FPrevWasDot := False;
      if not FHeaderActive then
        ClearPending;
    end;
    Inc(FPos);
  end;
end;

procedure TControlFlowEndScanner.ScanSpan(const Span: TBodySpan);
begin
  FStackCount := 0;
  FPrevWasDot := False;
  ClearPending;
  FHeaderActive := False;
  FPos := Span.StartByte;
  FLimit := Span.EndByte - 1;
  if FLimit > Length(FSource) then
    FLimit := Length(FSource);

  while FPos <= FLimit do
  begin
    if ByteInIntervals(FPos, FBuilder.InactiveSpans) then
      Inc(FPos)
    else if IsCommentOrStringStart(FSource, FPos, FLimit) then
    begin
      FPos := CommentOrStringEnd(FSource, FPos, FLimit, FBuilder.NestedComments);
      FPrevWasDot := False;
    end
    else if TopIsKind(cbkAsm) then
      StepInAsm
    else
      StepInCode(Span.IsBeginBlock);
  end;
end;

procedure TControlFlowEndScanner.Scan(const Spans: TBodySpanArray);
var
  SpanIdx: Integer;
begin
  for SpanIdx := 0 to High(Spans) do
    ScanSpan(Spans[SpanIdx]);
end;

procedure TInlayHintBuilder.CollectControlFlowEndHints;
var
  Scanner: TControlFlowEndScanner;
begin
  Scanner := TControlFlowEndScanner.Create(Self);
  try
    Scanner.Scan(FBodySpans);
  finally
    Scanner.Free;
  end;
end;

{ Producer 1d: Long class/record/interface/object/helper type `end;` hints }

procedure TInlayHintBuilder.CollectTypeEndHints(FirstNode: TCodeTreeNode);
var
  Node, Child, StructNode: TCodeTreeNode;
  TypeStartByte, TypeEndByte, StructStartByte, StructEndByte: Integer;
begin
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
        AddBlockEndHint(TypeStartByte, StructEndByte, Trim(Tool.ExtractDefinitionName(Node)));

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

procedure TInlayHintBuilder.CollectEnumAndConstHints(FirstNode: TCodeTreeNode);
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
    StartPos := Document.ByteIndexToPosition(SB);
    EndPos := Document.ByteIndexToPosition(EB);
    if not LineSpanOverlapsRange(StartPos.Line, EndPos.Line, FRange) then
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
          Hint.Position := Document.ByteIndexToPosition(MemEnd);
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
    DeclPos := Document.ByteIndexToPosition(SB);
    if not LineSpanOverlapsRange(DeclPos.Line, DeclPos.Line, FRange) then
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
    Hint.Position := Document.ByteIndexToPosition(NameEndByte);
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
        if FSettings.EnumValues then
          HandleEnumType(Node);
      ctnConstDefinition:
        if FSettings.ConstTypes then
          HandleConstDef(Node);
    else
      if Node.FirstChild <> nil then
        CollectEnumAndConstHints(Node.FirstChild);
    end;
    Node := Node.NextBrother;
  end;
end;

{ Producer 3: Call-site parameter names & var/out/constref pass modes }

procedure TInlayHintBuilder.CollectBodyIntervals(FirstNode: TCodeTreeNode);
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
        N := Length(FBodySpans);
        SetLength(FBodySpans, N + 1);
        FBodySpans[N].StartByte := SB;
        FBodySpans[N].EndByte := EB;
        FBodySpans[N].IsBeginBlock := Node.Desc = ctnBeginBlock;
      end;
    end
    else if Node.FirstChild <> nil then
      CollectBodyIntervals(Node.FirstChild);
    Node := Node.NextBrother;
  end;
end;

procedure TInlayHintBuilder.ScanCallSites;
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
      if IsCommentOrStringStart(Source, P, Limit) then
      begin
        P := CommentOrStringEnd(Source, P, Limit, NestedComments);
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
    ParenPos := Document.ByteIndexToPosition(ParenByte + 1);
    Y := ParenPos.Line + 1;
    X := Utf16ColToByteIndex(Document.GetLineText(ParenPos.Line), ParenPos.Character);
    if X < 1 then
      X := 1;

    CodeToolBoss.ClearError;
    Contexts := nil;
    try
      if not CodeToolBoss.FindCodeContext(Buffer, X, Y, Contexts) then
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
        IdentPos := Document.ByteIndexToPosition(IdentByte);
        IdentY := IdentPos.Line + 1;
        IdentX := Utf16ColToByteIndex(Document.GetLineText(IdentPos.Line), IdentPos.Character);
        if IdentX < 1 then
          IdentX := 1;

        CodeToolBoss.ClearError;
        DeclCode := nil;
        DeclX := 0;
        DeclY := 0;
        if CodeToolBoss.FindDeclaration(Buffer, IdentX, IdentY, DeclCode, DeclX, DeclY,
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

        ArgPos := Document.ByteIndexToPosition(CallArgs[K].StartByte);
        if not PosInLspRange(ArgPos, FRange) then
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

        ShowPass := FSettings.ParameterPassMode and AgreePass and
          ((FirstPass = 'var') or (FirstPass = 'out') or (FirstPass = 'constref'));

        case FSettings.ParameterNames of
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
  FStartMs := GetTickCount64;
  for SpanIdx := 0 to High(FBodySpans) do
  begin
    I := FBodySpans[SpanIdx].StartByte;
    Len := FBodySpans[SpanIdx].EndByte - 1;
    if Len > Length(Source) then
      Len := Length(Source);

    while I <= Len do
    begin
      if (GetTickCount64 - FStartMs) >= INLAY_CALL_BUDGET_MS then
        Exit;

      if ByteInIntervals(I, InactiveSpans) then
      begin
        Inc(I);
        Continue;
      end;

      if IsCommentOrStringStart(Source, I, Len) then
      begin
        I := CommentOrStringEnd(Source, I, Len, NestedComments);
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
              ArgStartPos := Document.ByteIndexToPosition(Args[K].StartByte);
              ArgEndPos := Document.ByteIndexToPosition(Args[K].EndByte);
              if LineSpanOverlapsRange(ArgStartPos.Line, ArgEndPos.Line, FRange) then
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

function TInlayHintBuilder.Build: TLspInlayHintArray;
begin
  if FSettings.BlockEndings then
    CollectEndIfHints;

  if HasTree then
  begin
    if FSettings.BlockEndings then
    begin
      CollectProcEndHints(Tool.Tree.Root);
      CollectTypeEndHints(Tool.Tree.Root);
    end;

    if FSettings.EnumValues or FSettings.ConstTypes then
      CollectEnumAndConstHints(Tool.Tree.Root);

    if FSettings.BlockEndings or (FSettings.ParameterNames <> pnhmNone) or FSettings.ParameterPassMode then
    begin
      FBodySpans := nil;
      CollectBodyIntervals(Tool.Tree.Root);
      if Length(FBodySpans) > 0 then
      begin
        SortBodySpans(FBodySpans);
        if FSettings.BlockEndings then
          CollectControlFlowEndHints;
        if (FSettings.ParameterNames <> pnhmNone) or FSettings.ParameterPassMode then
          ScanCallSites;
      end;
    end;
  end;

  SetLength(FHints, FHintCount);
  SortHints(FHints);
  Result := FHints;
end;

function BuildPascalInlayHints(SymbolIndex: TNikSymbolIndex; const Uri, FilePath: string;
  Doc: TLspDocument; const Range: TLspRange; const Settings: TNikInlayHintSettings;
  const ExtraDefines, ExtraUndefines: array of string): TLspInlayHintArray;
var
  Builder: TInlayHintBuilder;
begin
  Result := nil;
  Builder := TInlayHintBuilder.Create(Range, Settings);
  try
    if Builder.Load(SymbolIndex, Uri, FilePath, Doc, ExtraDefines, ExtraUndefines) then
      Result := Builder.Build;
  finally
    Builder.Free;
  end;
end;
{$pop}

end.
