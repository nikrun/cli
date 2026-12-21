unit nik.lsp.manifest.cursor;

{ What the cursor points at in nik.yaml: a key, a value or a list item, with the field of the manifest it
  belongs to. Hover, definition and completion start from it. }

interface

uses
  SysUtils, nik.yaml.lexer, nik.protocol.rpc.lsp.types, nik.lsp.manifest.document;

type
  TManifestCursorRole = (
    mcrNone,  // a comment, a mapping or list as a whole, a section nik.yaml does not have
    mcrKey,
    mcrValue,
    mcrItem   // an item of a block list or of [a, b]
  );

  TManifestCursor = record
    Role: TManifestCursorRole;
    Line: TManifestLine;
    ParentLine: Integer;       // the key the cursor is below, -1 at the document root
    Section: TManifestSection;
    Field: string;             // the field at the cursor ('toolchain.fpc', 'build.unitPaths', 'root.program')
    Token: string;             // decoded
    Quoting: TYamlQuoting;     // whether the cursor is inside '...' or "..."
    TokenIsInvalid: Boolean;   // no value nik would read (open quotes, an unknown escape)
    TokenInFlow: Boolean;      // an item of [a, b]
    TokenRange: TLspRange;     // without the quotes: what a hover shows and a completion replaces
    IsNewKey: Boolean;         // the key has no colon yet
    IsFirstItem: Boolean;      // the first item of its list; a single value counts as one
    AfterDelimiter: Boolean;   // only blanks since ':', '-' or ','
    ExistingKeys: TStringArray; // the other keys of the mapping, for a key
  end;

function LocateManifestCursor(Doc: TManifestDocument; const Position: TLspPosition): TManifestCursor;

implementation

uses
  Math, nik.types, nik.protocol.rpc.utf16;

{ True when the value of the field is a mapping, written on the lines below it. }
function HoldsMapping(const SectionName, Key: string): Boolean;
begin
  if SectionName = 'root' then
    Result := MatchesAny(Key, ['program', 'library', 'package', 'template'])
  else if MatchesAny(SectionName, ['artifact', 'test', 'subOverlay']) then
    Result := MatchesAny(Key, ['toolchain', 'build', 'dependencies', 'test', 'targets', 'profiles', 'windows'])
  else if SectionName = 'build' then
    Result := Key = 'warnings'
  else if SectionName = 'windows' then
    Result := MatchesAny(Key, ['info', 'manifest'])
  else
    Result := MatchesAny(SectionName, ['targets', 'profiles']);
end;

{ True when there are only blanks, and at least one, between the byte Delimiter and the cursor. }
function OnlyBlanksSince(const Text: string; Delimiter, CursorByte: Integer): Boolean;
var
  I: Integer;
begin
  for I := Delimiter + 1 to CursorByte - 1 do
    if not IsSpaceOrTab(Text[I]) then
      Exit(False);
  Result := CursorByte > Delimiter + 1;
end;

{ Makes the scalar Raw the token at the cursor; an empty one is a place to insert at CursorByte. }
procedure SetToken(var Cursor: TManifestCursor; const Raw: TYamlSpan; CursorByte: Integer);
var
  Scalar: TYamlScalar;
begin
  Scalar := DecodeYamlScalar(Cursor.Line.Text, Raw);
  Cursor.Token := Scalar.Text;
  Cursor.Quoting := Scalar.Quoting;
  Cursor.TokenIsInvalid := Scalar.Problem.Found;
  if (Scalar.Quoting = yqNone) and (Scalar.Text = '') then
    Cursor.TokenRange := Cursor.Line.RangeOf(TYamlSpan.Create(CursorByte, CursorByte - 1))
  else
    Cursor.TokenRange := Cursor.Line.RangeOf(Scalar.Source);
end;

procedure SetKey(var Cursor: TManifestCursor; Doc: TManifestDocument; const Raw: TYamlSpan;
  Indent, CursorByte: Integer);
begin
  Cursor.Role := mcrKey;
  SetToken(Cursor, Raw, CursorByte);
  Cursor.Field := Cursor.Section.Field(Cursor.Token);
  Cursor.ExistingKeys := Doc.KeysOfMapping(Cursor.ParentLine, Indent, Cursor.Line.Number);
end;

{ An item of a block list ('- item'). }
procedure SetBlockItem(var Cursor: TManifestCursor; Doc: TManifestDocument; CursorByte: Integer);
var
  I: Integer;
begin
  Cursor.Role := mcrItem;
  Cursor.Field := Cursor.Section.Name;
  Cursor.IsFirstItem := True;
  if Cursor.ParentLine >= 0 then
    for I := Cursor.ParentLine + 1 to Cursor.Line.Number - 1 do
      if Doc[I].Tokens.IsSequenceItem then
        Cursor.IsFirstItem := False;
  Cursor.AfterDelimiter := OnlyBlanksSince(Cursor.Line.Text, Cursor.Line.Tokens.Content.First, CursorByte);
  SetToken(Cursor, Cursor.Line.Tokens.Item, CursorByte);
end;

{ The item at the cursor when it is between the brackets of [a, b]. }
procedure SetFlowItem(var Cursor: TManifestCursor; CursorByte: Integer);
var
  Flow: TYamlFlowTokens;
  Value: TYamlSpan;
  Index: Integer;
begin
  Value := Cursor.Line.Tokens.Value;
  if (Cursor.Line.Text[Value.First] <> '[') or (CursorByte <= Value.First) then
    Exit;
  Flow := TokenizeYamlFlow(Cursor.Line.Text, Value);
  if (Flow.CloseByte > 0) and (CursorByte > Flow.CloseByte) then
    Exit;
  Index := 0;
  while (Index < High(Flow.Parts)) and (CursorByte > Flow.Parts[Index].Last + 1) do
    Inc(Index);
  Cursor.Role := mcrItem;
  Cursor.TokenInFlow := True;
  Cursor.IsFirstItem := Index = 0;
  Cursor.AfterDelimiter := (Index > 0) and
    OnlyBlanksSince(Cursor.Line.Text, Flow.Parts[Index].First - 1, CursorByte);
  SetToken(Cursor, Flow.Parts[Index], CursorByte);
end;

{ The cursor is behind the colon of 'key: value'. }
procedure SetValue(var Cursor: TManifestCursor; CursorByte: Integer);
begin
  Cursor.Field := Cursor.Section.Field(Cursor.Line.KeyName);
  if Cursor.Line.HasFlowValue then
    SetFlowItem(Cursor, CursorByte)
  else if not HoldsMapping(Cursor.Section.Name, Cursor.Line.KeyName) then
  begin
    Cursor.Role := mcrValue;
    Cursor.IsFirstItem := True;
    Cursor.AfterDelimiter := OnlyBlanksSince(Cursor.Line.Text, Cursor.Line.Tokens.ColonByte, CursorByte);
    SetToken(Cursor, Cursor.Line.Tokens.Value, CursorByte);
  end;
end;

function LocateManifestCursor(Doc: TManifestDocument; const Position: TLspPosition): TManifestCursor;
var
  CursorByte, Indent: Integer;
  InIndentation: Boolean;
begin
  Result := Default(TManifestCursor);
  if (Position.Line < 0) or (Position.Line >= Doc.LineCount) then
    Exit;
  Result.Line := Doc[Position.Line];
  CursorByte := Utf16ColToByteIndex(Result.Line.Text, Position.Character);
  if (Result.Line.Tokens.CommentStart > 0) and (CursorByte > Result.Line.Tokens.CommentStart) then
    Exit;

  // In the blanks before the text the column of the cursor is the indentation of what is typed there
  InIndentation := Result.Line.Tokens.IsBlank or (CursorByte <= Result.Line.Tokens.Indent);
  Indent := Result.Line.Tokens.Indent;
  if InIndentation then
    Indent := Max(CursorByte - 1, 0);
  Result.ParentLine := Doc.ParentLineAt(Position.Line, Indent,
    Result.Line.Tokens.IsSequenceItem and not InIndentation);
  Result.Section := Doc.SectionBelow(Result.ParentLine);
  if Result.Section.Name = '' then
    Exit;

  if (not InIndentation) and Result.Line.Tokens.IsSequenceItem then
    SetBlockItem(Result, Doc, CursorByte)
  else if (not InIndentation) and (Result.Line.Tokens.ColonByte > 0) then
  begin
    if CursorByte <= Result.Line.Tokens.ColonByte then
      SetKey(Result, Doc, Result.Line.Tokens.Key, Indent, CursorByte)
    else
      SetValue(Result, CursorByte);
  end
  else if not Result.Section.IsList then
  begin
    Result.IsNewKey := True;
    if InIndentation then
      SetKey(Result, Doc, TYamlSpan.Create(CursorByte, CursorByte - 1), Indent, CursorByte)
    else
      SetKey(Result, Doc, Result.Line.KeyOrContent, Indent, CursorByte);
  end;
end;

end.
