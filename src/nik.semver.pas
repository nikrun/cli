unit nik.semver;

{ Pure Semantic Versioning 2.0.0 parsing, comparison, formatting, constraint evaluation, and
  minimal/latest candidate selection, independent of packages and Git. }

interface

uses
  SysUtils, nik.types;

type
  { Parsed Semantic Versioning 2.0.0 version (MAJOR.MINOR.PATCH with optional pre-release and
    build metadata). Equality and ordering follow SemVer precedence (ignoring BuildMeta/RawTag). }
  TSemVer = record
    Major: Int64;
    Minor: Int64;
    Patch: Int64;
    PreRelease: string;
    BuildMeta: string;
    RawTag: string;

    class function TryParse(const Raw: string; out Ver: TSemVer; AllowLeadingV: Boolean = True): Boolean;
      static;
    class function TryParseCore(const Raw: string; out Ver: TSemVer; AllowLeadingV: Boolean = False): Boolean;
      static;
    function CoreString: string;
    function ToString: string;
    function CompareCoreTo(const Other: TSemVer): Integer;
    function CompareTo(const Other: TSemVer): Integer;
    function IsPreRelease: Boolean;
    function HasBuildMeta: Boolean;

    class operator =(const A, B: TSemVer): Boolean;
    class operator <>(const A, B: TSemVer): Boolean;
    class operator <(const A, B: TSemVer): Boolean;
    class operator <=(const A, B: TSemVer): Boolean;
    class operator >(const A, B: TSemVer): Boolean;
    class operator >=(const A, B: TSemVer): Boolean;
  end;
  TSemVerArray = array of TSemVer;

  TSemVerOperator = (
    svoEqual,
    svoGreaterThan,
    svoGreaterThanOrEqual,
    svoLessThan,
    svoLessThanOrEqual
  );

  { Single comparison term inside a TSemVerConstraint (e.g. '>=1.2.0'). }
  TSemVerComparator = record
    OperatorKind: TSemVerOperator;
    Target: TSemVer;
    function Matches(const Ver: TSemVer): Boolean;
  end;
  TSemVerComparatorArray = array of TSemVerComparator;

  { Parsed SemVer version constraint (e.g. '^1.2.0', '~0.4.0', '>=1.0.0 <2.0.0') and candidate
    selection helpers. }
  TSemVerConstraint = record
    RawText: string;
    Comparators: TSemVerComparatorArray;

    class function TryParse(const RawSpec: string; out Constraint: TSemVerConstraint;
      out ErrMsg: string): Boolean; static;
    function Matches(const Ver: TSemVer): Boolean;
    class function MatchesAll(const Ver: TSemVer; const Constraints: array of TSemVerConstraint): Boolean;
      static;
    class function SelectMinimal(const Candidates: array of TSemVer;
      const Constraints: array of TSemVerConstraint; out Chosen: TSemVer): Boolean; static;
    class function SelectLatest(const Candidates: array of TSemVer;
      const Constraints: array of TSemVerConstraint; out Chosen: TSemVer): Boolean; static;
  end;
  TSemVerConstraintArray = array of TSemVerConstraint;

{ Trims Raw and removes a single leading 'v' or 'V'. }
function StripLeadingV(const Raw: string): string;

implementation

function StripLeadingV(const Raw: string): string;
begin
  Result := Trim(Raw);
  if (Result <> '') and ((Result[1] = 'v') or (Result[1] = 'V')) then
    Delete(Result, 1, 1);
end;

function IsIdentChar(Ch: Char): Boolean; inline;
begin
  Result := IsAsciiDigit(Ch) or
            ((Ch >= 'a') and (Ch <= 'z')) or
            ((Ch >= 'A') and (Ch <= 'Z')) or
            (Ch = '-');
end;

function ParseStrictNonNegInt(const S: string; out Value: Int64): Boolean;
var
  I: Integer;
  Acc: Int64;
begin
  Result := False;
  Value := 0;
  if S = '' then
    Exit;
  if (Length(S) > 1) and (S[1] = '0') then
    Exit;
  Acc := 0;
  for I := 1 to Length(S) do
  begin
    if not IsAsciiDigit(S[I]) then
      Exit;
    if Acc > (High(Int64) - 9) div 10 then
      Exit;
    Acc := Acc * 10 + (Ord(S[I]) - Ord('0'));
  end;
  Value := Acc;
  Result := True;
end;

function ValidateDotIdentifiers(const S: string; ForPreRelease: Boolean): Boolean;
var
  I, StartPos: Integer;
  Seg: string;
  AllDigits: Boolean;
  J: Integer;
begin
  if S = '' then
    Exit(False);

  StartPos := 1;
  for I := 1 to Length(S) + 1 do
  begin
    if (I > Length(S)) or (S[I] = '.') then
    begin
      Seg := Copy(S, StartPos, I - StartPos);
      if Seg = '' then
        Exit(False);
      AllDigits := True;
      for J := 1 to Length(Seg) do
      begin
        if not IsIdentChar(Seg[J]) then
          Exit(False);
        if not IsAsciiDigit(Seg[J]) then
          AllDigits := False;
      end;
      // SemVer 2.0: numeric pre-release identifiers must not include leading zeroes
      if ForPreRelease and AllDigits and (Length(Seg) > 1) and (Seg[1] = '0') then
        Exit(False);
      StartPos := I + 1;
    end;
  end;
  Result := True;
end;

function SplitDots(const S: string): TStringArray;
var
  I, StartPos, Count: Integer;
begin
  Result := nil;
  if S = '' then
    Exit;
  StartPos := 1;
  Count := 0;
  for I := 1 to Length(S) + 1 do
  begin
    if (I > Length(S)) or (S[I] = '.') then
    begin
      SetLength(Result, Count + 1);
      Result[Count] := Copy(S, StartPos, I - StartPos);
      Inc(Count);
      StartPos := I + 1;
    end;
  end;
end;

function ComparePreRelease(const A, B: string): Integer;
var
  PartsA, PartsB: TStringArray;
  I, MinLen: Integer;
  NumA, NumB: Boolean;
  ValA, ValB: Int64;
begin
  if (A = '') and (B = '') then
    Exit(0);
  // Normal version has higher precedence than pre-release
  if A = '' then
    Exit(1);
  if B = '' then
    Exit(-1);

  PartsA := SplitDots(A);
  PartsB := SplitDots(B);
  if Length(PartsA) < Length(PartsB) then
    MinLen := Length(PartsA)
  else
    MinLen := Length(PartsB);

  for I := 0 to MinLen - 1 do
  begin
    if PartsA[I] = PartsB[I] then
      Continue;

    NumA := IsDigitsOnly(PartsA[I]);
    NumB := IsDigitsOnly(PartsB[I]);
    if NumA and NumB then
    begin
      if ParseStrictNonNegInt(PartsA[I], ValA) and ParseStrictNonNegInt(PartsB[I], ValB) then
      begin
        if ValA < ValB then
          Exit(-1)
        else
          Exit(1);
      end;
      // Fallback for arbitrarily long digit sequences: shorter string is smaller
      if Length(PartsA[I]) <> Length(PartsB[I]) then
      begin
        if Length(PartsA[I]) < Length(PartsB[I]) then
          Exit(-1)
        else
          Exit(1);
      end;
    end
    else if NumA and (not NumB) then
      Exit(-1) // Numeric identifiers always have lower precedence than non-numeric
    else if (not NumA) and NumB then
      Exit(1);

    if PartsA[I] < PartsB[I] then
      Exit(-1)
    else
      Exit(1);
  end;

  if Length(PartsA) < Length(PartsB) then
    Result := -1
  else if Length(PartsA) > Length(PartsB) then
    Result := 1
  else
    Result := 0;
end;

{ TSemVer }

class function TSemVer.TryParse(const Raw: string; out Ver: TSemVer; AllowLeadingV: Boolean): Boolean;
var
  S, CorePart: string;
  PlusPos, DashPos, Dot1, Dot2: Integer;
  MajStr, MinStr, PatStr: string;
begin
  Result := False;
  Ver := Default(TSemVer);
  S := Trim(Raw);
  if S = '' then
    Exit;

  Ver.RawTag := S;
  if AllowLeadingV then
    S := StripLeadingV(S);

  if S = '' then
    Exit;

  PlusPos := Pos('+', S);
  if PlusPos > 0 then
  begin
    Ver.BuildMeta := Copy(S, PlusPos + 1, MaxInt);
    if not ValidateDotIdentifiers(Ver.BuildMeta, False) then
      Exit;
    S := Copy(S, 1, PlusPos - 1);
  end;

  DashPos := Pos('-', S);
  if DashPos > 0 then
  begin
    Ver.PreRelease := Copy(S, DashPos + 1, MaxInt);
    if not ValidateDotIdentifiers(Ver.PreRelease, True) then
      Exit;
    CorePart := Copy(S, 1, DashPos - 1);
  end
  else
    CorePart := S;

  Dot1 := Pos('.', CorePart);
  if Dot1 <= 1 then
    Exit;
  MajStr := Copy(CorePart, 1, Dot1 - 1);
  CorePart := Copy(CorePart, Dot1 + 1, MaxInt);

  Dot2 := Pos('.', CorePart);
  if Dot2 <= 1 then
    Exit;
  MinStr := Copy(CorePart, 1, Dot2 - 1);
  PatStr := Copy(CorePart, Dot2 + 1, MaxInt);
  if Pos('.', PatStr) > 0 then
    Exit;

  if not ParseStrictNonNegInt(MajStr, Ver.Major) then
    Exit;
  if not ParseStrictNonNegInt(MinStr, Ver.Minor) then
    Exit;
  if not ParseStrictNonNegInt(PatStr, Ver.Patch) then
    Exit;

  Result := True;
end;

class function TSemVer.TryParseCore(const Raw: string; out Ver: TSemVer; AllowLeadingV: Boolean): Boolean;
begin
  Result := TSemVer.TryParse(Raw, Ver, AllowLeadingV) and
            (Ver.PreRelease = '') and (Ver.BuildMeta = '');
  if not Result then
    Ver := Default(TSemVer);
end;

function TSemVer.CoreString: string;
begin
  Result := Format('%d.%d.%d', [Major, Minor, Patch]);
end;

function TSemVer.ToString: string;
begin
  Result := CoreString;
  if PreRelease <> '' then
    Result := Result + '-' + PreRelease;
end;

function TSemVer.CompareCoreTo(const Other: TSemVer): Integer;
begin
  if Major <> Other.Major then
  begin
    if Major < Other.Major then Exit(-1) else Exit(1);
  end;
  if Minor <> Other.Minor then
  begin
    if Minor < Other.Minor then Exit(-1) else Exit(1);
  end;
  if Patch <> Other.Patch then
  begin
    if Patch < Other.Patch then Exit(-1) else Exit(1);
  end;
  Result := 0;
end;

function TSemVer.CompareTo(const Other: TSemVer): Integer;
begin
  Result := CompareCoreTo(Other);
  if Result = 0 then
    Result := ComparePreRelease(PreRelease, Other.PreRelease);
end;

function TSemVer.IsPreRelease: Boolean;
begin
  Result := PreRelease <> '';
end;

function TSemVer.HasBuildMeta: Boolean;
begin
  Result := BuildMeta <> '';
end;

class operator TSemVer.=(const A, B: TSemVer): Boolean;
begin
  Result := A.CompareTo(B) = 0;
end;

class operator TSemVer.<>(const A, B: TSemVer): Boolean;
begin
  Result := A.CompareTo(B) <> 0;
end;

class operator TSemVer.<(const A, B: TSemVer): Boolean;
begin
  Result := A.CompareTo(B) < 0;
end;

class operator TSemVer.<=(const A, B: TSemVer): Boolean;
begin
  Result := A.CompareTo(B) <= 0;
end;

class operator TSemVer.>(const A, B: TSemVer): Boolean;
begin
  Result := A.CompareTo(B) > 0;
end;

class operator TSemVer.>=(const A, B: TSemVer): Boolean;
begin
  Result := A.CompareTo(B) >= 0;
end;

{ TSemVerComparator }

{$push}{$warn 6018 off}
function TSemVerComparator.Matches(const Ver: TSemVer): Boolean;
begin
  case OperatorKind of
    svoEqual:              Result := Ver = Target;
    svoGreaterThan:        Result := Ver > Target;
    svoGreaterThanOrEqual: Result := Ver >= Target;
    svoLessThan:           Result := Ver < Target;
    svoLessThanOrEqual:    Result := Ver <= Target;
  else
    raise ENikError.Create('Internal error: unexpected SemVer comparator operator.');
  end;
end;
{$pop}

procedure AppendComparator(var List: TSemVerComparatorArray; OperatorKind: TSemVerOperator;
  const Target: TSemVer);
var
  N: Integer;
begin
  N := Length(List);
  SetLength(List, N + 1);
  List[N].OperatorKind := OperatorKind;
  List[N].Target := Target;
end;

function MakeCoreSemVer(Maj, Min, Pat: Int64): TSemVer;
begin
  Result := Default(TSemVer);
  Result.Major := Maj;
  Result.Minor := Min;
  Result.Patch := Pat;
end;

function SplitConstraintTokens(const Raw: string): TStringArray;
var
  S, Tok: string;
  I, StartPos, Count: Integer;
begin
  Result := nil;
  // Normalize operator spacing (e.g. '>= 1.2.0' -> '>=1.2.0', '^ 1.0.0' -> '^1.0.0')
  S := StringReplace(Raw, ',', ' ', [rfReplaceAll]);
  S := Trim(S);
  if S = '' then
    Exit;

  StartPos := 1;
  Count := 0;
  I := 1;
  while I <= Length(S) do
  begin
    while (I <= Length(S)) and ((S[I] = ' ') or (S[I] = #9)) do
      Inc(I);
    if I > Length(S) then
      Break;

    StartPos := I;
    while (I <= Length(S)) and (S[I] <> ' ') and (S[I] <> #9) do
      Inc(I);
    Tok := Copy(S, StartPos, I - StartPos);

    // Join standalone operator token ('>=', '<=', '>', '<', '=', '^', '~') with next version token
    if ((Tok = '>=') or (Tok = '<=') or (Tok = '>') or (Tok = '<') or
        (Tok = '=') or (Tok = '^') or (Tok = '~')) then
    begin
      while (I <= Length(S)) and ((S[I] = ' ') or (S[I] = #9)) do
        Inc(I);
      StartPos := I;
      while (I <= Length(S)) and (S[I] <> ' ') and (S[I] <> #9) do
        Inc(I);
      Tok := Tok + Copy(S, StartPos, I - StartPos);
    end;

    SetLength(Result, Count + 1);
    Result[Count] := Tok;
    Inc(Count);
  end;
end;

function TryParseSingleToken(const Token: string; var Comps: TSemVerComparatorArray;
  out ErrMsg: string): Boolean;
var
  VerStr: string;
  BaseVer, UpperVer: TSemVer;
begin
  Result := False;
  ErrMsg := '';

  if Token = '*' then
  begin
    AppendComparator(Comps, svoGreaterThanOrEqual, MakeCoreSemVer(0, 0, 0));
    Exit(True);
  end;

  if Copy(Token, 1, 1) = '^' then
  begin
    VerStr := Copy(Token, 2, MaxInt);
    if not TSemVer.TryParse(VerStr, BaseVer, True) then
    begin
      ErrMsg := Format('Invalid SemVer version in caret constraint `%s` (expected ^MAJOR.MINOR.PATCH).', [Token]);
      Exit(False);
    end;
    if BaseVer.Major > 0 then
      UpperVer := MakeCoreSemVer(BaseVer.Major + 1, 0, 0)
    else if BaseVer.Minor > 0 then
      UpperVer := MakeCoreSemVer(0, BaseVer.Minor + 1, 0)
    else
      UpperVer := MakeCoreSemVer(0, 0, BaseVer.Patch + 1);

    AppendComparator(Comps, svoGreaterThanOrEqual, BaseVer);
    AppendComparator(Comps, svoLessThan, UpperVer);
    Exit(True);
  end;

  if Copy(Token, 1, 1) = '~' then
  begin
    VerStr := Copy(Token, 2, MaxInt);
    if not TSemVer.TryParse(VerStr, BaseVer, True) then
    begin
      ErrMsg := Format('Invalid SemVer version in tilde constraint `%s` (expected ~MAJOR.MINOR.PATCH).', [Token]);
      Exit(False);
    end;
    UpperVer := MakeCoreSemVer(BaseVer.Major, BaseVer.Minor + 1, 0);
    AppendComparator(Comps, svoGreaterThanOrEqual, BaseVer);
    AppendComparator(Comps, svoLessThan, UpperVer);
    Exit(True);
  end;

  if Copy(Token, 1, 2) = '>=' then
  begin
    if not TSemVer.TryParse(Copy(Token, 3, MaxInt), BaseVer, True) then
    begin
      ErrMsg := Format('Invalid SemVer version in constraint `%s`.', [Token]);
      Exit(False);
    end;
    AppendComparator(Comps, svoGreaterThanOrEqual, BaseVer);
    Exit(True);
  end;

  if Copy(Token, 1, 2) = '<=' then
  begin
    if not TSemVer.TryParse(Copy(Token, 3, MaxInt), BaseVer, True) then
    begin
      ErrMsg := Format('Invalid SemVer version in constraint `%s`.', [Token]);
      Exit(False);
    end;
    AppendComparator(Comps, svoLessThanOrEqual, BaseVer);
    Exit(True);
  end;

  if Copy(Token, 1, 1) = '>' then
  begin
    if not TSemVer.TryParse(Copy(Token, 2, MaxInt), BaseVer, True) then
    begin
      ErrMsg := Format('Invalid SemVer version in constraint `%s`.', [Token]);
      Exit(False);
    end;
    AppendComparator(Comps, svoGreaterThan, BaseVer);
    Exit(True);
  end;

  if Copy(Token, 1, 1) = '<' then
  begin
    if not TSemVer.TryParse(Copy(Token, 2, MaxInt), BaseVer, True) then
    begin
      ErrMsg := Format('Invalid SemVer version in constraint `%s`.', [Token]);
      Exit(False);
    end;
    AppendComparator(Comps, svoLessThan, BaseVer);
    Exit(True);
  end;

  if Copy(Token, 1, 1) = '=' then
    VerStr := Copy(Token, 2, MaxInt)
  else
    VerStr := Token;

  if not TSemVer.TryParse(VerStr, BaseVer, True) then
  begin
    ErrMsg := Format(
      'Invalid version specifier `%s`. Use SemVer (e.g. ^0.1.0, ~1.2.0, 1.2.3).',
      [Token]);
    Exit(False);
  end;

  AppendComparator(Comps, svoEqual, BaseVer);
  Result := True;
end;

{ TSemVerConstraint }

class function TSemVerConstraint.TryParse(const RawSpec: string; out Constraint: TSemVerConstraint;
  out ErrMsg: string): Boolean;
var
  Tokens: TStringArray;
  I: Integer;
begin
  Result := False;
  Constraint := Default(TSemVerConstraint);
  Constraint.RawText := Trim(RawSpec);
  ErrMsg := '';

  Tokens := SplitConstraintTokens(RawSpec);
  if Length(Tokens) = 0 then
  begin
    ErrMsg := 'Version constraint cannot be empty.';
    Exit(False);
  end;

  for I := 0 to High(Tokens) do
    if not TryParseSingleToken(Tokens[I], Constraint.Comparators, ErrMsg) then
      Exit(False);

  Result := True;
end;

function TSemVerConstraint.Matches(const Ver: TSemVer): Boolean;
var
  I: Integer;
  AllowsPre: Boolean;
begin
  if Length(Comparators) = 0 then
    Exit(False);

  // Pre-release versions only match if at least one comparator explicitly targets a pre-release on the same M.m.p
  if Ver.IsPreRelease then
  begin
    AllowsPre := False;
    for I := 0 to High(Comparators) do
    begin
      if Comparators[I].Target.IsPreRelease and
         (Comparators[I].Target.Major = Ver.Major) and
         (Comparators[I].Target.Minor = Ver.Minor) and
         (Comparators[I].Target.Patch = Ver.Patch) then
      begin
        AllowsPre := True;
        Break;
      end;
    end;
    if not AllowsPre then
      Exit(False);
  end;

  for I := 0 to High(Comparators) do
    if not Comparators[I].Matches(Ver) then
      Exit(False);

  Result := True;
end;

class function TSemVerConstraint.MatchesAll(const Ver: TSemVer;
  const Constraints: array of TSemVerConstraint): Boolean;
var
  I: Integer;
begin
  for I := Low(Constraints) to High(Constraints) do
    if not Constraints[I].Matches(Ver) then
      Exit(False);
  Result := True;
end;

{ The matching candidate that Direction (-1 lowest, 1 highest) prefers; one pass over the candidates. }
function SelectMatchingVersion(const Candidates: array of TSemVer;
  const Constraints: array of TSemVerConstraint; Direction: Integer; out Chosen: TSemVer): Boolean;
var
  I, Best: Integer;
begin
  Chosen := Default(TSemVer);
  Best := -1;
  for I := 0 to High(Candidates) do
    if ((Best < 0) or (Candidates[I].CompareTo(Candidates[Best]) * Direction > 0)) and
       TSemVerConstraint.MatchesAll(Candidates[I], Constraints) then
      Best := I;
  Result := Best >= 0;
  if Result then
    Chosen := Candidates[Best];
end;

class function TSemVerConstraint.SelectMinimal(const Candidates: array of TSemVer;
  const Constraints: array of TSemVerConstraint; out Chosen: TSemVer): Boolean;
begin
  Result := SelectMatchingVersion(Candidates, Constraints, -1, Chosen);
end;

class function TSemVerConstraint.SelectLatest(const Candidates: array of TSemVer;
  const Constraints: array of TSemVerConstraint; out Chosen: TSemVer): Boolean;
begin
  Result := SelectMatchingVersion(Candidates, Constraints, 1, Chosen);
end;

end.
