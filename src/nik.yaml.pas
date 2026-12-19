unit nik.yaml;

interface

uses
  SysUtils, Classes, nik.types;

type
  TYamlNodeKind = (ynkNull, ynkScalar, ynkSequence, ynkMapping);

  TYamlNode = class;
  TYamlNodeArray = array of TYamlNode;

  TYamlKeyValue = record
    Key: string;
    KeyLine: Integer;
    Value: TYamlNode;
  end;
  TYamlKeyValueArray = array of TYamlKeyValue;

  TYamlNode = class
  private
    FKind: TYamlNodeKind;
    FLine: Integer;
    FScalarValue: string;
    FQuoted: Boolean;
    FItems: TYamlNodeArray;
    FEntries: TYamlKeyValueArray;
  public
    constructor CreateNull(ALine: Integer);
    constructor CreateScalar(const AValue: string; AQuoted: Boolean; ALine: Integer);
    constructor CreateSequence(ALine: Integer);
    constructor CreateMapping(ALine: Integer);
    destructor Destroy; override;

    procedure AddItem(AItem: TYamlNode);
    procedure AddEntry(const AKey: string; AKeyLine: Integer; AValue: TYamlNode; const ASourceName: string);

    function Count: Integer;
    function GetItem(AIndex: Integer): TYamlNode;
    function EntryCount: Integer;
    function GetEntry(AIndex: Integer): TYamlKeyValue;
    function Find(const AKey: string): TYamlNode;
    { The value of Key, nil when the key is missing or has no value ('key:' or 'key: null'). }
    function FindValue(const Key: string): TYamlNode;
    function HasKey(const AKey: string): Boolean;

    function AsBoolean(out AVal: Boolean): Boolean;
    function AsInteger(out AVal: Integer): Boolean;

    property Kind: TYamlNodeKind read FKind;
    property Line: Integer read FLine;
    property ScalarValue: string read FScalarValue;
    property Quoted: Boolean read FQuoted;
  end;

function ParseYamlText(const AText: string; const ASourceName: string = 'nik.yaml'): TYamlNode;
function ParseYamlFile(const AFilePath: string): TYamlNode;

{ True when AValue can be written as an unquoted (plain) value in block context (`key: value`)
  and ParseYamlText reads exactly AValue back. }
function YamlPlainScalarSafe(const AValue: string): Boolean;
{ Writes AValue as a double-quoted scalar that ParseYamlText reads back unchanged. }
function YamlQuoteDouble(const AValue: string): string;
{ Writes Value as a scalar that ParseYamlText reads back unchanged: plain when that is safe and ForceQuote is
  not set, else double-quoted. }
function YamlScalar(const Value: string; ForceQuote: Boolean = False): string;

implementation

uses
  nik.fs;

type
  TYamlLine = record
    LineNo: Integer;
    Indent: Integer;
    Content: string; // Trimmed of leading spaces, trailing comments, and trailing whitespace
  end;
  TYamlLineArray = array of TYamlLine;

{ TYamlNode }

constructor TYamlNode.CreateNull(ALine: Integer);
begin
  inherited Create;
  FKind := ynkNull;
  FLine := ALine;
end;

constructor TYamlNode.CreateScalar(const AValue: string; AQuoted: Boolean; ALine: Integer);
begin
  inherited Create;
  FKind := ynkScalar;
  FScalarValue := AValue;
  FQuoted := AQuoted;
  FLine := ALine;
end;

constructor TYamlNode.CreateSequence(ALine: Integer);
begin
  inherited Create;
  FKind := ynkSequence;
  FLine := ALine;
end;

constructor TYamlNode.CreateMapping(ALine: Integer);
begin
  inherited Create;
  FKind := ynkMapping;
  FLine := ALine;
end;

destructor TYamlNode.Destroy;
var
  I: Integer;
begin
  for I := 0 to High(FItems) do
    FItems[I].Free;
  FItems := nil;

  for I := 0 to High(FEntries) do
    FEntries[I].Value.Free;
  FEntries := nil;

  inherited Destroy;
end;

procedure TYamlNode.AddItem(AItem: TYamlNode);
var
  N: Integer;
begin
  N := Length(FItems);
  SetLength(FItems, N + 1);
  FItems[N] := AItem;
end;

procedure TYamlNode.AddEntry(const AKey: string; AKeyLine: Integer; AValue: TYamlNode; const ASourceName: string);
var
  I, N: Integer;
begin
  for I := 0 to High(FEntries) do
    if FEntries[I].Key = AKey then
    begin
      AValue.Free;
      RaiseSourceError(ASourceName, AKeyLine,
        Format('Duplicate key ''%s'' (first defined at line %d).', [AKey, FEntries[I].KeyLine]));
    end;

  N := Length(FEntries);
  SetLength(FEntries, N + 1);
  FEntries[N].Key := AKey;
  FEntries[N].KeyLine := AKeyLine;
  FEntries[N].Value := AValue;
end;

function TYamlNode.Count: Integer;
begin
  Result := Length(FItems);
end;

function TYamlNode.GetItem(AIndex: Integer): TYamlNode;
begin
  Result := FItems[AIndex];
end;

function TYamlNode.EntryCount: Integer;
begin
  Result := Length(FEntries);
end;

function TYamlNode.GetEntry(AIndex: Integer): TYamlKeyValue;
begin
  Result := FEntries[AIndex];
end;

function TYamlNode.Find(const AKey: string): TYamlNode;
var
  I: Integer;
begin
  Result := nil;
  if FKind <> ynkMapping then
    Exit;
  for I := 0 to High(FEntries) do
    if FEntries[I].Key = AKey then
      Exit(FEntries[I].Value);
end;

function TYamlNode.FindValue(const Key: string): TYamlNode;
begin
  Result := Find(Key);
  if (Result <> nil) and (Result.Kind = ynkNull) then
    Result := nil;
end;

function TYamlNode.HasKey(const AKey: string): Boolean;
begin
  Result := Find(AKey) <> nil;
end;

function TYamlNode.AsBoolean(out AVal: Boolean): Boolean;
var
  Lower: string;
begin
  Result := False;
  if (FKind <> ynkScalar) or FQuoted then
    Exit;
  Lower := LowerCase(Trim(FScalarValue));
  if (Lower = 'true') or (Lower = 'yes') or (Lower = 'on') then
  begin
    AVal := True;
    Exit(True);
  end;
  if (Lower = 'false') or (Lower = 'no') or (Lower = 'off') then
  begin
    AVal := False;
    Exit(True);
  end;
end;

function TYamlNode.AsInteger(out AVal: Integer): Boolean;
var
  Code, I, Start: Integer;
  Text: string;
begin
  Result := False;
  if (FKind <> ynkScalar) or FQuoted then
    Exit;
  // Plain decimal integers only: Val would also accept '$FF', '&17', '%101' and '0x1'.
  Text := Trim(FScalarValue);
  Start := 1;
  if (Text <> '') and ((Text[1] = '-') or (Text[1] = '+')) then
    Start := 2;
  if Start > Length(Text) then
    Exit;
  for I := Start to Length(Text) do
    if (Text[I] < '0') or (Text[I] > '9') then
      Exit;
  Val(Text, AVal, Code);
  Result := (Code = 0);
end;

{ Lexing & Scalar Helpers }

// A quote character or a flow collection opens a node only where a node can start: at the
// beginning of the text or after a structural indicator ('- ', ': ', and inside a flow
// collection also ',', '[', '{'). Inside a plain scalar such as "Don't panic" or
// "a, 'b" (block context) it is an ordinary character.
function NodeStartsAt(const S: string; Position: Integer; InFlow: Boolean): Boolean;
var
  J: Integer;
  SawBlank: Boolean;
begin
  J := Position - 1;
  SawBlank := False;
  while (J >= 1) and ((S[J] = ' ') or (S[J] = #9)) do
  begin
    Dec(J);
    SawBlank := True;
  end;
  if J < 1 then
    Exit(True);
  case S[J] of
    ',', '[', '{': Result := InFlow;
    ':': Result := SawBlank;
    '-': Result := (J = 1) and SawBlank;
  else
    Result := False;
  end;
end;

// Tracks the flow nesting while a line is scanned: in block context '[' and '{' open a flow
// collection only at the start of a node, inside one every bracket counts.
procedure TrackFlowBracket(const S: string; Position: Integer; StartsInFlow: Boolean;
  var DepthBracket, DepthBrace: Integer);
var
  InFlow: Boolean;
begin
  InFlow := StartsInFlow or (DepthBracket > 0) or (DepthBrace > 0);
  case S[Position] of
    '[': if InFlow or NodeStartsAt(S, Position, False) then Inc(DepthBracket);
    '{': if InFlow or NodeStartsAt(S, Position, False) then Inc(DepthBrace);
    ']': if DepthBracket > 0 then Dec(DepthBracket);
    '}': if DepthBrace > 0 then Dec(DepthBrace);
  else
    raise ENikError.Create('Internal error: unexpected flow bracket.');
  end;
end;

function StripInlineComment(const S: string; ALineNo: Integer; const ASourceName: string): string;
var
  I, Len, DepthBracket, DepthBrace: Integer;
  InSingle, InDouble, InFlow: Boolean;
  Ch: Char;
begin
  InSingle := False;
  InDouble := False;
  DepthBracket := 0;
  DepthBrace := 0;
  Len := Length(S);
  I := 1;
  while I <= Len do
  begin
    Ch := S[I];
    if InSingle then
    begin
      if Ch = '''' then
      begin
        if (I < Len) and (S[I + 1] = '''') then
          Inc(I)
        else
          InSingle := False;
      end;
    end
    else if InDouble then
    begin
      if (Ch = '\') and (I < Len) then
        Inc(I)
      else if Ch = '"' then
        InDouble := False;
    end
    else
    begin
      InFlow := (DepthBracket > 0) or (DepthBrace > 0);
      if (Ch = '''') and NodeStartsAt(S, I, InFlow) then
        InSingle := True
      else if (Ch = '"') and NodeStartsAt(S, I, InFlow) then
        InDouble := True
      else if Ch in ['[', ']', '{', '}'] then
        TrackFlowBracket(S, I, False, DepthBracket, DepthBrace)
      else if (Ch = '#') and ((I = 1) or (S[I - 1] = ' ') or (S[I - 1] = #9)) then
        Exit(TrimRight(Copy(S, 1, I - 1)));
    end;
    Inc(I);
  end;

  if InSingle or InDouble then
    RaiseSourceError(ASourceName, ALineNo, 'Unterminated quoted string.');

  Result := TrimRight(S);
end;

function CodePointToUtf8(CodePoint: Cardinal): string;
begin
  if CodePoint < $80 then
    Result := Chr(CodePoint)
  else if CodePoint < $800 then
    Result := Chr($C0 or (CodePoint shr 6)) + Chr($80 or (CodePoint and $3F))
  else if CodePoint < $10000 then
    Result := Chr($E0 or (CodePoint shr 12)) + Chr($80 or ((CodePoint shr 6) and $3F)) +
      Chr($80 or (CodePoint and $3F))
  else
    Result := Chr($F0 or (CodePoint shr 18)) + Chr($80 or ((CodePoint shr 12) and $3F)) +
      Chr($80 or ((CodePoint shr 6) and $3F)) + Chr($80 or (CodePoint and $3F));
end;

// Escape sequences of YAML 1.2 double-quoted scalars; anything else is an error, as in YAML.
function UnescapeDoubleQuoted(const AInner: string; ALineNo: Integer; const ASourceName: string): string;
var
  I, J, Len, Digits: Integer;
  Ch, Esc: Char;
  CodePoint: Cardinal;
begin
  Result := '';
  Len := Length(AInner);
  I := 1;
  while I <= Len do
  begin
    Ch := AInner[I];
    if Ch = '\' then
    begin
      if I = Len then
        RaiseSourceError(ASourceName, ALineNo, 'Trailing backslash in double-quoted string.');
      Inc(I);
      Esc := AInner[I];
      case Esc of
        '"':  Result := Result + '"';
        '\':  Result := Result + '\';
        '/':  Result := Result + '/';
        ' ':  Result := Result + ' ';
        #9, 't': Result := Result + #9;
        '0':  Result := Result + #0;
        'a':  Result := Result + #7;
        'b':  Result := Result + #8;
        'n':  Result := Result + #10;
        'v':  Result := Result + #11;
        'f':  Result := Result + #12;
        'r':  Result := Result + #13;
        'e':  Result := Result + #27;
        'N':  Result := Result + CodePointToUtf8($85);
        '_':  Result := Result + CodePointToUtf8($A0);
        'L':  Result := Result + CodePointToUtf8($2028);
        'P':  Result := Result + CodePointToUtf8($2029);
        'x', 'u', 'U':
          begin
            case Esc of
              'x': Digits := 2;
              'u': Digits := 4;
              'U': Digits := 8;
            else
              raise ENikError.Create('Internal error: unexpected escape.');
            end;
            if I + Digits > Len then
              RaiseSourceError(ASourceName, ALineNo,
                Format('Escape ''\%s'' needs %d hexadecimal digits in double-quoted string.', [Esc, Digits]));
            CodePoint := 0;
            for J := I + 1 to I + Digits do
            begin
              case AInner[J] of
                '0'..'9': CodePoint := CodePoint * 16 + Cardinal(Ord(AInner[J]) - Ord('0'));
                'a'..'f': CodePoint := CodePoint * 16 + Cardinal(Ord(AInner[J]) - Ord('a') + 10);
                'A'..'F': CodePoint := CodePoint * 16 + Cardinal(Ord(AInner[J]) - Ord('A') + 10);
              else
                RaiseSourceError(ASourceName, ALineNo,
                  Format('Escape ''\%s'' needs %d hexadecimal digits in double-quoted string.', [Esc, Digits]));
              end;
            end;
            if (CodePoint >= $D800) and (CodePoint <= $DFFF) then
              RaiseSourceError(ASourceName, ALineNo,
                Format('Escape ''%s'' is a UTF-16 surrogate, not a character; write the character itself.',
                  [Copy(AInner, I - 1, Digits + 2)]));
            if CodePoint > $10FFFF then
              RaiseSourceError(ASourceName, ALineNo,
                Format('Escape ''%s'' is beyond the last Unicode character.', [Copy(AInner, I - 1, Digits + 2)]));
            Result := Result + CodePointToUtf8(CodePoint);
            Inc(I, Digits);
          end;
      else
        RaiseSourceError(ASourceName, ALineNo,
          Format('Unknown escape sequence ''\%s'' in double-quoted string; use single quotes for text with ' +
            'backslashes (''C:\dir'') or write paths with ''/''.', [Esc]));
      end;
    end
    else
      Result := Result + Ch;
    Inc(I);
  end;
end;

{ The index of the quote that closes the quoted value S (S[1] is the opening quote): in double quotes the
  first quote not escaped with a backslash, in single quotes the first apostrophe not doubled. 0 if none. }
function ClosingQuoteIndex(const S: string): Integer;
var
  I: Integer;
begin
  I := 2;
  while I <= Length(S) do
  begin
    if (S[1] = '"') and (S[I] = '\') then
      Inc(I)
    else if S[I] = S[1] then
    begin
      if (S[1] = '''') and (I < Length(S)) and (S[I + 1] = '''') then
        Inc(I)
      else
        Exit(I);
    end;
    Inc(I);
  end;
  Result := 0;
end;

function ParseScalarNode(const ARaw: string; ALineNo: Integer; const ASourceName: string): TYamlNode;
var
  S, Lower: string;
  Len: Integer;
begin
  S := Trim(ARaw);
  Len := Length(S);
  if Len = 0 then
    Exit(TYamlNode.CreateNull(ALineNo));

  if (S[1] = '"') then
  begin
    // The value ends at its closing quote: a quote inside must be escaped, nothing may follow
    if (Len < 2) or (ClosingQuoteIndex(S) <> Len) then
      RaiseSourceError(ASourceName, ALineNo,
        'Malformed double-quoted value: escape a quote inside it as \" and put nothing after the closing quote.');
    Exit(TYamlNode.CreateScalar(UnescapeDoubleQuoted(Copy(S, 2, Len - 2), ALineNo, ASourceName), True, ALineNo));
  end;

  if (S[1] = '''') then
  begin
    if (Len < 2) or (ClosingQuoteIndex(S) <> Len) then
      RaiseSourceError(ASourceName, ALineNo,
        'Malformed single-quoted value: write an apostrophe inside it twice ('''') and put nothing after the ' +
        'closing quote.');
    Exit(TYamlNode.CreateScalar(StringReplace(Copy(S, 2, Len - 2), '''''', '''', [rfReplaceAll]), True, ALineNo));
  end;

  if (S[1] = '&') or (S[1] = '*') or (S[1] = '!') then
    RaiseSourceError(ASourceName, ALineNo,
      Format('YAML anchors, aliases and tags are not supported (''%s''); quote the value to use it literally.', [S]));

  if (S[1] = '|') or (S[1] = '>') then
    RaiseSourceError(ASourceName, ALineNo,
      Format('Block scalars (''%s'') are not supported; write the value on one line and quote the value ' +
        'if it contains special characters (use \n in double quotes for line breaks).', [S]));

  if (S[1] = '@') or (S[1] = '`') then
    RaiseSourceError(ASourceName, ALineNo,
      Format('''%s'' is a reserved YAML indicator and cannot start a plain value (''%s''); quote the value.', [S[1], S]));

  Lower := LowerCase(S);
  if (Lower = 'null') or (Lower = '~') then
    Exit(TYamlNode.CreateNull(ALineNo));

  Result := TYamlNode.CreateScalar(S, False, ALineNo);
end;

function UnquoteKey(const ARawKey: string; ALineNo: Integer; const ASourceName: string): string;
var
  Node: TYamlNode;
begin
  Node := ParseScalarNode(ARawKey, ALineNo, ASourceName);
  try
    if (Node.Kind <> ynkScalar) or (Node.ScalarValue = '') then
      RaiseSourceError(ASourceName, ALineNo, 'Mapping key cannot be empty.');
    Result := Node.ScalarValue;
  finally
    Node.Free;
  end;
end;

function SplitKeyValue(const AText: string; InFlow: Boolean; out ARawKey, ARawVal: string): Boolean;
var
  I, Len, DepthBracket, DepthBrace: Integer;
  InSingle, InDouble, Nested: Boolean;
  Ch: Char;
begin
  Result := False;
  ARawKey := '';
  ARawVal := '';
  InSingle := False;
  InDouble := False;
  DepthBracket := 0;
  DepthBrace := 0;
  Len := Length(AText);
  I := 1;
  while I <= Len do
  begin
    Ch := AText[I];
    if InSingle then
    begin
      if Ch = '''' then
      begin
        if (I < Len) and (AText[I + 1] = '''') then
          Inc(I)
        else
          InSingle := False;
      end;
    end
    else if InDouble then
    begin
      if (Ch = '\') and (I < Len) then
        Inc(I)
      else if Ch = '"' then
        InDouble := False;
    end
    else
    begin
      Nested := InFlow or (DepthBracket > 0) or (DepthBrace > 0);
      if (Ch = '''') and NodeStartsAt(AText, I, Nested) then
        InSingle := True
      else if (Ch = '"') and NodeStartsAt(AText, I, Nested) then
        InDouble := True
      else if Ch in ['[', ']', '{', '}'] then
        TrackFlowBracket(AText, I, InFlow, DepthBracket, DepthBrace)
      else if (Ch = ':') and (DepthBracket = 0) and (DepthBrace = 0) and
              ((I = Len) or (AText[I + 1] = ' ') or (AText[I + 1] = #9)) then
      begin
        ARawKey := Trim(Copy(AText, 1, I - 1));
        ARawVal := Trim(Copy(AText, I + 1, MaxInt));
        Exit(ARawKey <> '');
      end;
    end;
    Inc(I);
  end;
end;

const
  MAX_FLOW_DEPTH = 64;

function ParseFlowNodeAt(const AText: string; ALineNo: Integer; const ASourceName: string;
  ADepth: Integer): TYamlNode; forward;

function SplitFlowItems(const AInner: string; ALineNo: Integer; const ASourceName: string): TStringArray;
var
  I, StartPos, Len, DepthBracket, DepthBrace, Count: Integer;
  InSingle, InDouble: Boolean;
  Ch: Char;
  Part: string;
begin
  Result := nil;
  if Trim(AInner) = '' then
    Exit;

  InSingle := False;
  InDouble := False;
  DepthBracket := 0;
  DepthBrace := 0;
  StartPos := 1;
  Count := 0;
  Len := Length(AInner);
  I := 1;

  while I <= Len do
  begin
    Ch := AInner[I];
    if InSingle then
    begin
      if Ch = '''' then
      begin
        if (I < Len) and (AInner[I + 1] = '''') then
          Inc(I)
        else
          InSingle := False;
      end;
    end
    else if InDouble then
    begin
      if (Ch = '\') and (I < Len) then
        Inc(I)
      else if Ch = '"' then
        InDouble := False;
    end
    else
    begin
      if (Ch = '''') and NodeStartsAt(AInner, I, True) then
        InSingle := True
      else if (Ch = '"') and NodeStartsAt(AInner, I, True) then
        InDouble := True
      else if Ch = '[' then
        Inc(DepthBracket)
      else if Ch = ']' then
      begin
        Dec(DepthBracket);
        if DepthBracket < 0 then
          RaiseSourceError(ASourceName, ALineNo, 'Unexpected closing '']'' in flow collection.');
      end
      else if Ch = '{' then
        Inc(DepthBrace)
      else if Ch = '}' then
      begin
        Dec(DepthBrace);
        if DepthBrace < 0 then
          RaiseSourceError(ASourceName, ALineNo, 'Unexpected closing ''}'' in flow collection.');
      end
      else if (Ch = ',') and (DepthBracket = 0) and (DepthBrace = 0) then
      begin
        Part := Trim(Copy(AInner, StartPos, I - StartPos));
        if Part <> '' then
        begin
          SetLength(Result, Count + 1);
          Result[Count] := Part;
          Inc(Count);
        end;
        StartPos := I + 1;
      end;
    end;
    Inc(I);
  end;

  if (DepthBracket <> 0) or (DepthBrace <> 0) or InSingle or InDouble then
    RaiseSourceError(ASourceName, ALineNo, 'Unclosed flow collection or quoted string.');

  Part := Trim(Copy(AInner, StartPos, MaxInt));
  if Part <> '' then
  begin
    SetLength(Result, Count + 1);
    Result[Count] := Part;
  end;
end;

function ParseFlowNodeAt(const AText: string; ALineNo: Integer; const ASourceName: string;
  ADepth: Integer): TYamlNode;
var
  S, RawKey, RawVal, Key: string;
  Len, I: Integer;
  Parts: TStringArray;
  Child: TYamlNode;
begin
  if ADepth > MAX_FLOW_DEPTH then
    RaiseSourceError(ASourceName, ALineNo, 'Flow collection is nested too deeply.');

  S := Trim(AText);
  Len := Length(S);

  if (Len >= 2) and (S[1] = '[') and (S[Len] = ']') then
  begin
    Result := TYamlNode.CreateSequence(ALineNo);
    try
      Parts := SplitFlowItems(Copy(S, 2, Len - 2), ALineNo, ASourceName);
      for I := 0 to High(Parts) do
        Result.AddItem(ParseFlowNodeAt(Parts[I], ALineNo, ASourceName, ADepth + 1));
    except
      Result.Free;
      raise;
    end;
    Exit;
  end;

  if (Len >= 2) and (S[1] = '{') and (S[Len] = '}') then
  begin
    Result := TYamlNode.CreateMapping(ALineNo);
    try
      Parts := SplitFlowItems(Copy(S, 2, Len - 2), ALineNo, ASourceName);
      for I := 0 to High(Parts) do
      begin
        if not SplitKeyValue(Parts[I], True, RawKey, RawVal) then
          RaiseSourceError(ASourceName, ALineNo,
            Format('Invalid entry ''%s'' in flow mapping (expected key: value).', [Parts[I]]));
        // Key first: the value node is owned by nobody until AddEntry takes it.
        Key := UnquoteKey(RawKey, ALineNo, ASourceName);
        Child := ParseFlowNodeAt(RawVal, ALineNo, ASourceName, ADepth + 1);
        Result.AddEntry(Key, ALineNo, Child, ASourceName);
      end;
    except
      Result.Free;
      raise;
    end;
    Exit;
  end;

  if (Len >= 1) and ((S[1] = '[') or (S[1] = '{')) then
    RaiseSourceError(ASourceName, ALineNo,
      'Unclosed inline collection (keep [..] or {..} on a single line or use block indentation).');

  Result := ParseScalarNode(S, ALineNo, ASourceName);
end;

function ParseFlowNode(const AText: string; ALineNo: Integer; const ASourceName: string): TYamlNode;
begin
  Result := ParseFlowNodeAt(AText, ALineNo, ASourceName, 0);
end;

function IsSequenceLine(const AContent: string; out ARest: string): Boolean;
begin
  Result := False;
  ARest := '';
  if AContent = '-' then
    Exit(True);
  if (Length(AContent) >= 2) and (AContent[1] = '-') and ((AContent[2] = ' ') or (AContent[2] = #9)) then
  begin
    ARest := Trim(Copy(AContent, 3, MaxInt));
    Exit(True);
  end;
end;

function TokenizeYamlLines(const AText, ASourceName: string): TYamlLineArray;
var
  Normalized, RawLine, Stripped: string;
  StartPos, I, Len, LineNo, Indent, Count: Integer;
begin
  Result := nil;
  Normalized := StripUtf8Bom(AText);
  Normalized := StringReplace(Normalized, #13#10, #10, [rfReplaceAll]);
  Normalized := StringReplace(Normalized, #13, #10, [rfReplaceAll]);

  Len := Length(Normalized);
  StartPos := 1;
  LineNo := 0;
  Count := 0;
  I := 1;

  while I <= Len + 1 do
  begin
    if (I > Len) or (Normalized[I] = #10) then
    begin
      Inc(LineNo);
      RawLine := Copy(Normalized, StartPos, I - StartPos);
      StartPos := I + 1;

      Indent := 0;
      while (Indent < Length(RawLine)) and (RawLine[Indent + 1] = ' ') do
        Inc(Indent);

      if (Indent < Length(RawLine)) and (RawLine[Indent + 1] = #9) then
      begin
        // Blank lines and comment-only lines may carry tabs; only real content may not be tab-indented.
        Stripped := Trim(RawLine);
        if (Stripped = '') or (Stripped[1] = '#') then
        begin
          Inc(I);
          Continue;
        end;
        RaiseSourceError(ASourceName, LineNo,
          'Tab characters are not allowed for YAML indentation; use spaces.');
      end;

      Stripped := StripInlineComment(Copy(RawLine, Indent + 1, MaxInt), LineNo, ASourceName);
      if Stripped = '' then
      begin
        Inc(I);
        Continue;
      end;

      if (Indent = 0) and (Stripped = '---') and (Count = 0) then
      begin
        Inc(I);
        Continue;
      end;

      if (Indent = 0) and (Stripped = '...') then
        Break;

      SetLength(Result, Count + 1);
      Result[Count].LineNo := LineNo;
      Result[Count].Indent := Indent;
      Result[Count].Content := Stripped;
      Inc(Count);
    end;
    Inc(I);
  end;
end;

function ParseBlockNode(const ALines: TYamlLineArray; var AIdx: Integer;
  AExpectedIndent: Integer; const ASourceName: string): TYamlNode; forward;

procedure ParseMappingEntriesInto(AMap: TYamlNode; const ALines: TYamlLineArray;
  var AIdx: Integer; AMapIndent: Integer; const ASourceName: string);
var
  CurLine: TYamlLine;
  RawKey, RawVal, DummyRest, CleanKey: string;
  ChildNode: TYamlNode;
  NextIndent: Integer;
begin
  while AIdx <= High(ALines) do
  begin
    CurLine := ALines[AIdx];
    if CurLine.Indent < AMapIndent then
      Break;
    if CurLine.Indent > AMapIndent then
      RaiseSourceError(ASourceName, CurLine.LineNo,
        Format('Unexpected indentation (%d spaces, expected %d).', [CurLine.Indent, AMapIndent]));

    if IsSequenceLine(CurLine.Content, DummyRest) then
      Break;

    if not SplitKeyValue(CurLine.Content, False, RawKey, RawVal) then
      RaiseSourceError(ASourceName, CurLine.LineNo,
        Format('Expected ''key: value'' mapping entry, got ''%s''.', [CurLine.Content]));

    CleanKey := UnquoteKey(RawKey, CurLine.LineNo, ASourceName);
    Inc(AIdx);

    if RawVal <> '' then
      ChildNode := ParseFlowNode(RawVal, CurLine.LineNo, ASourceName)
    else
    begin
      if AIdx <= High(ALines) then
      begin
        NextIndent := ALines[AIdx].Indent;
        if NextIndent > AMapIndent then
          ChildNode := ParseBlockNode(ALines, AIdx, NextIndent, ASourceName)
        else if (NextIndent = AMapIndent) and IsSequenceLine(ALines[AIdx].Content, DummyRest) then
          ChildNode := ParseBlockNode(ALines, AIdx, NextIndent, ASourceName)
        else
          ChildNode := TYamlNode.CreateNull(CurLine.LineNo);
      end
      else
        ChildNode := TYamlNode.CreateNull(CurLine.LineNo);
    end;

    AMap.AddEntry(CleanKey, CurLine.LineNo, ChildNode, ASourceName);
  end;
end;

function ParseSequenceBlock(const ALines: TYamlLineArray; var AIdx: Integer;
  ASeqIndent: Integer; const ASourceName: string): TYamlNode;
var
  CurLine: TYamlLine;
  Rest, RawKey, RawVal, CleanKey, ItemRest: string;
  ItemMap, FirstVal, ItemNode: TYamlNode;
  EntryIndent, NextIndent: Integer;
begin
  Result := TYamlNode.CreateSequence(ALines[AIdx].LineNo);
  try
    while AIdx <= High(ALines) do
    begin
      CurLine := ALines[AIdx];
      if CurLine.Indent < ASeqIndent then
        Break;
      if CurLine.Indent > ASeqIndent then
        RaiseSourceError(ASourceName, CurLine.LineNo,
          Format('Unexpected indentation in sequence (%d spaces, expected %d).', [CurLine.Indent, ASeqIndent]));

      if not IsSequenceLine(CurLine.Content, Rest) then
        Break;

      Inc(AIdx);
      if Rest = '' then
      begin
        if (AIdx <= High(ALines)) and (ALines[AIdx].Indent > ASeqIndent) then
          ItemNode := ParseBlockNode(ALines, AIdx, ALines[AIdx].Indent, ASourceName)
        else
          ItemNode := TYamlNode.CreateNull(CurLine.LineNo);
        Result.AddItem(ItemNode);
      end
      else if (Rest[1] <> '[') and (Rest[1] <> '{') and SplitKeyValue(Rest, False, RawKey, RawVal) then
      begin
        // Inline mapping item starting on '- key: val'
        ItemMap := TYamlNode.CreateMapping(CurLine.LineNo);
        try
          CleanKey := UnquoteKey(RawKey, CurLine.LineNo, ASourceName);
          // Column of the key after '- ' (Rest starts at its first non-blank character).
          EntryIndent := ASeqIndent + Pos(Rest, CurLine.Content) - 1;
          if RawVal <> '' then
            FirstVal := ParseFlowNode(RawVal, CurLine.LineNo, ASourceName)
          else if (AIdx <= High(ALines)) and (ALines[AIdx].Indent > EntryIndent) then
            FirstVal := ParseBlockNode(ALines, AIdx, ALines[AIdx].Indent, ASourceName)
          else if (AIdx <= High(ALines)) and (ALines[AIdx].Indent = EntryIndent) and
                  IsSequenceLine(ALines[AIdx].Content, ItemRest) then
            // '- key:' followed by '- item' at the key's column, as allowed in a mapping.
            FirstVal := ParseBlockNode(ALines, AIdx, EntryIndent, ASourceName)
          else
            FirstVal := TYamlNode.CreateNull(CurLine.LineNo);

          ItemMap.AddEntry(CleanKey, CurLine.LineNo, FirstVal, ASourceName);

          if (AIdx <= High(ALines)) and (ALines[AIdx].Indent > ASeqIndent) then
          begin
            NextIndent := ALines[AIdx].Indent;
            ParseMappingEntriesInto(ItemMap, ALines, AIdx, NextIndent, ASourceName);
          end;
        except
          ItemMap.Free;
          raise;
        end;
        Result.AddItem(ItemMap);
      end
      else
        Result.AddItem(ParseFlowNode(Rest, CurLine.LineNo, ASourceName));
    end;
  except
    Result.Free;
    raise;
  end;
end;

function ParseBlockNode(const ALines: TYamlLineArray; var AIdx: Integer;
  AExpectedIndent: Integer; const ASourceName: string): TYamlNode;
var
  DummyRest, RawKey, RawVal: string;
begin
  if AIdx > High(ALines) then
    Exit(TYamlNode.CreateNull(0));

  if IsSequenceLine(ALines[AIdx].Content, DummyRest) then
    Exit(ParseSequenceBlock(ALines, AIdx, AExpectedIndent, ASourceName));

  if SplitKeyValue(ALines[AIdx].Content, False, RawKey, RawVal) then
  begin
    Result := TYamlNode.CreateMapping(ALines[AIdx].LineNo);
    try
      ParseMappingEntriesInto(Result, ALines, AIdx, AExpectedIndent, ASourceName);
    except
      Result.Free;
      raise;
    end;
    Exit;
  end;

  Result := ParseFlowNode(ALines[AIdx].Content, ALines[AIdx].LineNo, ASourceName);
  Inc(AIdx);
end;

function ParseYamlText(const AText: string; const ASourceName: string): TYamlNode;
var
  Lines: TYamlLineArray;
  Idx: Integer;
begin
  Lines := TokenizeYamlLines(AText, ASourceName);
  if Length(Lines) = 0 then
    Exit(TYamlNode.CreateMapping(1));

  Idx := 0;
  Result := ParseBlockNode(Lines, Idx, Lines[0].Indent, ASourceName);
  try
    if Idx <= High(Lines) then
      RaiseSourceError(ASourceName, Lines[Idx].LineNo,
        Format('Unexpected content ''%s'' at indentation %d.', [Lines[Idx].Content, Lines[Idx].Indent]));
  except
    Result.Free;
    raise;
  end;
end;

function ParseYamlFile(const AFilePath: string): TYamlNode;
begin
  Result := ParseYamlText(ReadFileTextUtf8(AFilePath), AFilePath);
end;

function YamlPlainScalarSafe(const AValue: string): Boolean;
var
  I: Integer;
  Lower: string;
begin
  Result := False;
  if AValue = '' then
    Exit;
  if (AValue[1] = ' ') or (AValue[1] = #9) or
     (AValue[Length(AValue)] = ' ') or (AValue[Length(AValue)] = #9) then
    Exit;
  // Characters that start a quoted scalar, a flow collection, a comment, an anchor, alias,
  // tag, block scalar, directive, or a reserved indicator.
  if AValue[1] in ['''', '"', '[', ']', '{', '}', '#', '&', '*', '!', '|', '>', '%', '@', '`', ',', '?'] then
    Exit;
  // '-' and ':' only start an indicator when followed by a blank (or when alone).
  if (AValue[1] = '-') and ((Length(AValue) = 1) or (AValue[2] = ' ') or (AValue[2] = #9)) then
    Exit;
  if (AValue[1] = ':') and ((Length(AValue) = 1) or (AValue[2] = ' ') or (AValue[2] = #9)) then
    Exit;
  if (Pos(' #', AValue) > 0) or (Pos(#9'#', AValue) > 0) or (Pos(': ', AValue) > 0) or
     (Pos(':'#9, AValue) > 0) or (AValue[Length(AValue)] = ':') then
    Exit;
  for I := 1 to Length(AValue) do
    if AValue[I] < #32 then
      Exit;
  Lower := LowerCase(AValue);
  if (Lower = 'null') or (Lower = '~') then
    Exit;
  Result := True;
end;

function YamlQuoteDouble(const AValue: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(AValue) do
  begin
    case AValue[I] of
      '\': Result := Result + '\\';
      '"': Result := Result + '\"';
      #10: Result := Result + '\n';
      #13: Result := Result + '\r';
      #9:  Result := Result + '\t';
      #0:  Result := Result + '\0';
    else
      Result := Result + AValue[I];
    end;
  end;
  Result := '"' + Result + '"';
end;

function YamlScalar(const Value: string; ForceQuote: Boolean): string;
begin
  if (not ForceQuote) and YamlPlainScalarSafe(Value) then
    Result := Value
  else
    Result := YamlQuoteDouble(Value);
end;

end.
