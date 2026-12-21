unit nik.yaml;

interface

uses
  SysUtils, Classes, nik.types, nik.yaml.lexer;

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

{ True when AValue can be written as an unquoted (plain) value (`key: value`), or with InFlow as an item of
  a flow collection (`[value]`), and ParseYamlText reads exactly AValue back. }
function YamlPlainScalarSafe(const AValue: string; InFlow: Boolean = False): Boolean;
{ Value as it is written between the quotes of a scalar with Quoting; ParseYamlText reads exactly Value back. }
function YamlEscape(const Value: string; Quoting: TYamlQuoting): string;
{ Writes AValue as a double-quoted scalar that ParseYamlText reads back unchanged. }
function YamlQuoteDouble(const AValue: string): string;
{ Writes Value as a scalar that ParseYamlText reads back unchanged: plain when that is safe and ForceQuote is
  not set, else double-quoted. InFlow: Value is an item of a flow collection. }
function YamlScalar(const Value: string; ForceQuote: Boolean = False; InFlow: Boolean = False): string;

implementation

uses
  nik.fs;

const
  MAX_FLOW_DEPTH = 64;

type
  TYamlSourceLine = record
    LineNo: Integer;
    Text: string;
    Tokens: TYamlLineTokens;
  end;

  { Reads a document line by line (nik.yaml.lexer) and builds its nodes; the first problem of a line is an
    error at that line. }
  TYamlParser = class
  private
    FSourceName: string;
    FLines: array of TYamlSourceLine; // without blank lines
    FCount: Integer;
    FIndex: Integer;
    procedure RaiseProblem(LineNo: Integer; const Problem: TYamlProblem);
    { Adds a line; False at the end of the document ('...'). }
    function AddLine(LineNo: Integer; const LineText: string): Boolean;
    procedure ReadLines(const DocText: string);
    { The current line exists and is indented by more than Indent. }
    function NextIsDeeper(Indent: Integer): Boolean;
    { The current line is a sequence item at Indent. }
    function NextIsItemAt(Indent: Integer): Boolean;
    function ParseScalar(const Line: TYamlSourceLine; const Raw: TYamlSpan): TYamlNode;
    function ParseKey(const Line: TYamlSourceLine; const Raw: TYamlSpan): string;
    function ParseFlowNode(const Line: TYamlSourceLine; const Raw: TYamlSpan; Depth: Integer = 0): TYamlNode;
    procedure ParseFlowEntry(const Line: TYamlSourceLine; const Part: TYamlSpan; Depth: Integer; Map: TYamlNode);
    procedure ParseMappingEntries(Map: TYamlNode; MapIndent: Integer);
    { The mapping of an item '- key: value' and the entries below it. }
    function ParseItemMapping(const Line: TYamlSourceLine): TYamlNode;
    function ParseSequence: TYamlNode;
    function ParseBlock: TYamlNode;
  public
    constructor Create(const DocText, SourceName: string);
    function Parse: TYamlNode;
  end;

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
        'Duplicate key `%s` (first defined at line %d).', [AKey, FEntries[I].KeyLine]);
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

{ TYamlParser }

constructor TYamlParser.Create(const DocText, SourceName: string);
begin
  inherited Create;
  FSourceName := SourceName;
  ReadLines(DocText);
end;

procedure TYamlParser.RaiseProblem(LineNo: Integer; const Problem: TYamlProblem);
begin
  if Problem.Found then
    RaiseSourceError(FSourceName, LineNo, Problem.Message);
end;

function TYamlParser.AddLine(LineNo: Integer; const LineText: string): Boolean;
var
  Tokens: TYamlLineTokens;
  Content: string;
begin
  Result := True;
  Tokens := TokenizeYamlLine(LineText);
  RaiseProblem(LineNo, Tokens.Problem);
  if Tokens.IsBlank then
    Exit;
  if Tokens.Indent = 0 then
  begin
    Content := Tokens.Content.TextIn(LineText);
    if (Content = '---') and (FCount = 0) then
      Exit;
    if Content = '...' then
      Exit(False);
  end;

  if FCount >= Length(FLines) then
    SetLength(FLines, FCount * 2 + 32);
  FLines[FCount].LineNo := LineNo;
  FLines[FCount].Text := LineText;
  FLines[FCount].Tokens := Tokens;
  Inc(FCount);
end;

procedure TYamlParser.ReadLines(const DocText: string);
var
  Normalized: string;
  StartPos, I, LineNo: Integer;
begin
  Normalized := StripUtf8Bom(DocText);
  Normalized := StringReplace(Normalized, #13#10, #10, [rfReplaceAll]);
  Normalized := StringReplace(Normalized, #13, #10, [rfReplaceAll]);

  StartPos := 1;
  LineNo := 0;
  for I := 1 to Length(Normalized) + 1 do
    if (I > Length(Normalized)) or (Normalized[I] = #10) then
    begin
      Inc(LineNo);
      if not AddLine(LineNo, Copy(Normalized, StartPos, I - StartPos)) then
        Exit;
      StartPos := I + 1;
    end;
end;

function TYamlParser.NextIsDeeper(Indent: Integer): Boolean;
begin
  Result := (FIndex < FCount) and (FLines[FIndex].Tokens.Indent > Indent);
end;

function TYamlParser.NextIsItemAt(Indent: Integer): Boolean;
begin
  Result := (FIndex < FCount) and (FLines[FIndex].Tokens.Indent = Indent) and
    FLines[FIndex].Tokens.IsSequenceItem;
end;

function TYamlParser.ParseScalar(const Line: TYamlSourceLine; const Raw: TYamlSpan): TYamlNode;
var
  Scalar: TYamlScalar;
  S: string;
begin
  Scalar := DecodeYamlScalar(Line.Text, Raw);
  RaiseProblem(Line.LineNo, Scalar.Problem);
  S := Scalar.Text;
  if Scalar.Quoting <> yqNone then
    Exit(TYamlNode.CreateScalar(S, True, Line.LineNo));
  if (S = '') or SameText(S, 'null') or (S = '~') then
    Exit(TYamlNode.CreateNull(Line.LineNo));

  if S[1] in ['&', '*', '!'] then
    RaiseSourceError(FSourceName, Line.LineNo,
      'YAML anchors, aliases and tags are not supported (`%s`); quote the value to use it literally.', [S]);

  if S[1] in ['|', '>'] then
    RaiseSourceError(FSourceName, Line.LineNo,
      'Block scalars (`%s`) are not supported; write the value on one line and quote the value ' +
      'if it contains special characters (use \n in double quotes for line breaks).', [S]);

  if S[1] in ['@', '`'] then
    RaiseSourceError(FSourceName, Line.LineNo,
      '`%s` is a reserved YAML indicator and cannot start a plain value (`%s`); quote the value.', [S[1], S]);

  Result := TYamlNode.CreateScalar(S, False, Line.LineNo);
end;

function TYamlParser.ParseKey(const Line: TYamlSourceLine; const Raw: TYamlSpan): string;
var
  Node: TYamlNode;
begin
  Node := ParseScalar(Line, Raw);
  try
    if (Node.Kind <> ynkScalar) or (Node.ScalarValue = '') then
      RaiseSourceError(FSourceName, Line.LineNo, 'Mapping key cannot be empty.');
    Result := Node.ScalarValue;
  finally
    Node.Free;
  end;
end;

procedure TYamlParser.ParseFlowEntry(const Line: TYamlSourceLine; const Part: TYamlSpan; Depth: Integer;
  Map: TYamlNode);
var
  KeySpan, ValueSpan: TYamlSpan;
  ColonByte: Integer;
  Key: string;
begin
  if not SplitYamlKeyValue(Line.Text, Part, True, ColonByte, KeySpan, ValueSpan) then
    RaiseSourceError(FSourceName, Line.LineNo,
      'Invalid entry `%s` in flow mapping (expected key: value).', [Part.TextIn(Line.Text)]);
  // Key first: the value node is owned by nobody until AddEntry takes it.
  Key := ParseKey(Line, KeySpan);
  Map.AddEntry(Key, Line.LineNo, ParseFlowNode(Line, ValueSpan, Depth), FSourceName);
end;

function TYamlParser.ParseFlowNode(const Line: TYamlSourceLine; const Raw: TYamlSpan;
  Depth: Integer): TYamlNode;
var
  Flow: TYamlFlowTokens;
  Part: TYamlSpan;
  I: Integer;
begin
  if Depth > MAX_FLOW_DEPTH then
    RaiseSourceError(FSourceName, Line.LineNo, 'Flow collection is nested too deeply.');
  if not IsYamlFlowCollection(Line.Text, Raw) then
    Exit(ParseScalar(Line, Raw));

  Flow := TokenizeYamlFlow(Line.Text, Raw);
  RaiseProblem(Line.LineNo, Flow.Problem);
  if Line.Text[Raw.First] = '[' then
    Result := TYamlNode.CreateSequence(Line.LineNo)
  else
    Result := TYamlNode.CreateMapping(Line.LineNo);
  try
    for I := 0 to High(Flow.Parts) do
    begin
      Part := Flow.Parts[I].Trimmed(Line.Text);
      if Part.IsEmpty then
        Continue;
      if Result.Kind = ynkSequence then
        Result.AddItem(ParseFlowNode(Line, Part, Depth + 1))
      else
        ParseFlowEntry(Line, Part, Depth + 1, Result);
    end;
  except
    Result.Free;
    raise;
  end;
end;

procedure TYamlParser.ParseMappingEntries(Map: TYamlNode; MapIndent: Integer);
var
  Line: TYamlSourceLine;
  Key: string;
  Child: TYamlNode;
begin
  while FIndex < FCount do
  begin
    Line := FLines[FIndex];
    if Line.Tokens.Indent < MapIndent then
      Break;
    if Line.Tokens.Indent > MapIndent then
      RaiseSourceError(FSourceName, Line.LineNo,
        'Unexpected indentation (%d spaces, expected %d).', [Line.Tokens.Indent, MapIndent]);
    if Line.Tokens.IsSequenceItem then
      Break;
    if not Line.Tokens.HasKey then
      RaiseSourceError(FSourceName, Line.LineNo,
        'Expected `key: value` mapping entry, got `%s`.', [Line.Tokens.Content.TextIn(Line.Text)]);

    Key := ParseKey(Line, Line.Tokens.Key);
    Inc(FIndex);
    if not Line.Tokens.Value.IsEmpty then
      Child := ParseFlowNode(Line, Line.Tokens.Value)
    else if NextIsDeeper(MapIndent) or NextIsItemAt(MapIndent) then
      Child := ParseBlock
    else
      Child := TYamlNode.CreateNull(Line.LineNo);
    Map.AddEntry(Key, Line.LineNo, Child, FSourceName);
  end;
end;

function TYamlParser.ParseItemMapping(const Line: TYamlSourceLine): TYamlNode;
var
  Key: string;
  First: TYamlNode;
  KeyIndent: Integer;
begin
  Result := TYamlNode.CreateMapping(Line.LineNo);
  try
    Key := ParseKey(Line, Line.Tokens.Key);
    KeyIndent := Line.Tokens.Item.First - 1;
    if not Line.Tokens.Value.IsEmpty then
      First := ParseFlowNode(Line, Line.Tokens.Value)
    else if NextIsDeeper(KeyIndent) or NextIsItemAt(KeyIndent) then
      // '- key:' may be followed by '- item' at the key's column, as in any mapping.
      First := ParseBlock
    else
      First := TYamlNode.CreateNull(Line.LineNo);
    Result.AddEntry(Key, Line.LineNo, First, FSourceName);

    if NextIsDeeper(Line.Tokens.Indent) then
      ParseMappingEntries(Result, FLines[FIndex].Tokens.Indent);
  except
    Result.Free;
    raise;
  end;
end;

function TYamlParser.ParseSequence: TYamlNode;
var
  Line: TYamlSourceLine;
  SeqIndent: Integer;
begin
  SeqIndent := FLines[FIndex].Tokens.Indent;
  Result := TYamlNode.CreateSequence(FLines[FIndex].LineNo);
  try
    while FIndex < FCount do
    begin
      Line := FLines[FIndex];
      if Line.Tokens.Indent < SeqIndent then
        Break;
      if Line.Tokens.Indent > SeqIndent then
        RaiseSourceError(FSourceName, Line.LineNo,
          'Unexpected indentation in sequence (%d spaces, expected %d).', [Line.Tokens.Indent, SeqIndent]);
      if not Line.Tokens.IsSequenceItem then
        Break;

      Inc(FIndex);
      if Line.Tokens.HasKey then
        Result.AddItem(ParseItemMapping(Line))
      else if not Line.Tokens.Item.IsEmpty then
        Result.AddItem(ParseFlowNode(Line, Line.Tokens.Item))
      else if NextIsDeeper(SeqIndent) then
        Result.AddItem(ParseBlock)
      else
        Result.AddItem(TYamlNode.CreateNull(Line.LineNo));
    end;
  except
    Result.Free;
    raise;
  end;
end;

{ The node that starts at the current line and has its indentation. }
function TYamlParser.ParseBlock: TYamlNode;
begin
  if FLines[FIndex].Tokens.IsSequenceItem then
    Exit(ParseSequence);

  if not FLines[FIndex].Tokens.HasKey then
  begin
    Result := ParseFlowNode(FLines[FIndex], FLines[FIndex].Tokens.Content.Trimmed(FLines[FIndex].Text));
    Inc(FIndex);
    Exit;
  end;

  Result := TYamlNode.CreateMapping(FLines[FIndex].LineNo);
  try
    ParseMappingEntries(Result, FLines[FIndex].Tokens.Indent);
  except
    Result.Free;
    raise;
  end;
end;

function TYamlParser.Parse: TYamlNode;
begin
  if FCount = 0 then
    Exit(TYamlNode.CreateMapping(1));
  Result := ParseBlock;
  try
    if FIndex < FCount then
      RaiseSourceError(FSourceName, FLines[FIndex].LineNo, 'Unexpected content `%s` at indentation %d.',
        [FLines[FIndex].Tokens.Content.TextIn(FLines[FIndex].Text), FLines[FIndex].Tokens.Indent]);
  except
    Result.Free;
    raise;
  end;
end;

function ParseYamlText(const AText: string; const ASourceName: string): TYamlNode;
var
  Parser: TYamlParser;
begin
  Parser := TYamlParser.Create(AText, ASourceName);
  try
    Result := Parser.Parse;
  finally
    Parser.Free;
  end;
end;

function ParseYamlFile(const AFilePath: string): TYamlNode;
begin
  Result := ParseYamlText(ReadFileTextUtf8(AFilePath), AFilePath);
end;

function YamlPlainScalarSafe(const AValue: string; InFlow: Boolean): Boolean;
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
    if (AValue[I] < #32) or (InFlow and (AValue[I] in [',', '[', ']', '{', '}'])) then
      Exit;
  Lower := LowerCase(AValue);
  if (Lower = 'null') or (Lower = '~') then
    Exit;
  Result := True;
end;

function EscapeDoubleQuoted(const Value: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(Value) do
    case Value[I] of
      '\': Result := Result + '\\';
      '"': Result := Result + '\"';
      #10: Result := Result + '\n';
      #13: Result := Result + '\r';
      #9:  Result := Result + '\t';
      #0:  Result := Result + '\0';
    else
      Result := Result + Value[I];
    end;
end;

{$push}{$warn 6018 off}
function YamlEscape(const Value: string; Quoting: TYamlQuoting): string;
begin
  case Quoting of
    yqNone: Result := Value;
    yqSingle: Result := StringReplace(Value, '''', '''''', [rfReplaceAll]);
    yqDouble: Result := EscapeDoubleQuoted(Value);
  else
    raise ENikError.CreateFmt('Unsupported TYamlQuoting ordinal: %d', [Ord(Quoting)]);
  end;
end;
{$pop}

function YamlQuoteDouble(const AValue: string): string;
begin
  Result := '"' + EscapeDoubleQuoted(AValue) + '"';
end;

function YamlScalar(const Value: string; ForceQuote, InFlow: Boolean): string;
begin
  if (not ForceQuote) and YamlPlainScalarSafe(Value, InFlow) then
    Result := Value
  else
    Result := YamlQuoteDouble(Value);
end;

end.
