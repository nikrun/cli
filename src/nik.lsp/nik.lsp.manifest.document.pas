unit nik.lsp.manifest.document;

{ An open nik.yaml as the language server features read it: its lines as the YAML tokenizer splits them, the
  key each line belongs to and the manifest section behind the keys above it. Every feature
  (nik.lsp.manifest.*) works on this model; none reads the text itself. }

interface

uses
  SysUtils, nik.pkg.types, nik.yaml.lexer, nik.protocol.rpc.lsp.types, nik.protocol.rpc.lsp.documents;

type
  { One 'key: value' of a mapping written in braces. }
  TManifestFlowEntry = record
    KeyName: string;
    Value: TYamlSpan;
  end;
  TManifestFlowEntryArray = array of TManifestFlowEntry;

  { One line of the manifest. }
  TManifestLine = record
    Number: Integer;     // 0-based
    Text: string;
    Tokens: TYamlLineTokens;
    KeyName: string;     // decoded, '' when the line has no key
    ParentLine: Integer; // the line of the key it belongs to, -1 at the document root
    { 'key:' or 'key: value', not the first entry of a list item ('- key: value'). }
    function IsEntry: Boolean;
    function HasFlowValue: Boolean;
    { Span decoded; '' when it is empty, a flow collection or no value nik would read. }
    function ScalarIn(const Span: TYamlSpan): string;
    function ScalarValue: string;
    { The items of Value, a list in brackets, without empty ones; nil when it is something else or not
      complete. }
    function ItemsIn(const Value: TYamlSpan): TYamlSpanArray;
    { The entries of Value, a mapping in braces; nil when it is something else. }
    function EntriesIn(const Value: TYamlSpan): TManifestFlowEntryArray;
    { What the cursor can name before the colon: the key, or all of a line that has no colon yet. }
    function KeyOrContent: TYamlSpan;
    function RangeOf(const Span: TYamlSpan): TLspRange;
    { Behind the byte LastByte. }
    function PositionAfter(LastByte: Integer): TLspPosition;
  end;

  { A section of the manifest: where the keys above a line lead. }
  TManifestSection = record
    Keys: TStringArray;   // from the document root
    RootArtifact: string; // 'program', 'library', 'package', 'template' or ''
    { 'root', 'artifact', 'test', 'targets', 'profiles', 'subOverlay' (one target or profile), 'toolchain',
      'build', 'warnings', 'dependencies', 'depMapping' (one dependency), 'windows', 'windows.info',
      'windows.manifest', or a list ('build.unitPaths'); '' when nik.yaml has no such section. }
    Name: string;
    IsOverlay: Boolean;   // inside test, targets or profiles
    class function Create(const SectionKeys: TStringArray): TManifestSection; static;
    { The section is a list: its lines have no keys. }
    function IsList: Boolean;
    { The dependency whose mapping (or a list in it) this is, '' elsewhere. }
    function DependencyName: string;
    { The name of a field in this section ('toolchain.fpc', 'root.program'). }
    function Field(const Key: string): string;
  private
    { The index in Keys behind the overlay keys: 'program.targets.linux' has 3 of them. }
    function FirstOwnKey: Integer;
    function NameOfArtifactSection: string;
  end;

  TManifestDocument = class
  private
    FLines: array of TManifestLine;
    FProjectDir: string;
    FLockLoaded: Boolean;
    FLock: TLockFile;
    function GetLine(Index: Integer): TManifestLine;
    function GetLineCount: Integer;
    function IsKeyOfMapping(LineNo, ParentLine, Indent: Integer): Boolean;
  public
    constructor Create(Source: TLspDocument; const ManifestPath: string);
    { The line of the key a key at Indent on line LineNo belongs to, for AsItem a list item there; -1 at the
      document root. }
    function ParentLineAt(LineNo, Indent: Integer; AsItem: Boolean): Integer;
    { The section below the key on line KeyLine, the document root for -1. }
    function SectionBelow(KeyLine: Integer): TManifestSection;
    function SectionOf(const Line: TManifestLine): TManifestSection;
    { The keys at Indent in the mapping below ParentLine, without the one on line ExceptLine. }
    function KeysOfMapping(ParentLine, Indent, ExceptLine: Integer): TStringArray;
    { The line of the key KeyName next to Entry in the same mapping, -1 when there is none. }
    function FindSibling(const Entry: TManifestLine; const KeyName: string): Integer;
    { nik.lock next to the manifest; one without packages when it is missing or unreadable. }
    function Lock: TLockFile;
    property Lines[Index: Integer]: TManifestLine read GetLine; default;
    property LineCount: Integer read GetLineCount;
    { The directory of the manifest, '' for a document without a file. }
    property ProjectDir: string read FProjectDir;
  end;

function MatchesAny(const Text: string; const Names: array of string): Boolean;
{ True when the value of Key is a list: its items may stand at the indentation of the key itself. }
function IsListKey(const Key: string): Boolean;
function IsEntryFileField(const Field: string): Boolean;
{ A search path of the build section ('build.unitPaths'). }
function IsDirectoryListField(const Field: string): Boolean;

implementation

uses
  nik.types, nik.manifest.kind, nik.pkg.lock, nik.protocol.rpc.utf16;

function MatchesAny(const Text: string; const Names: array of string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(Names) do
    if Names[I] = Text then
      Exit(True);
  Result := False;
end;

function IsListKey(const Key: string): Boolean;
begin
  Result := MatchesAny(Key, ['authors', 'modeSwitches', 'unitPaths', 'includePaths', 'libraryPaths',
    'objectPaths', 'resourcePaths', 'excludePaths', 'defines', 'undefines', 'checks', 'suppress',
    'linkLibraries', 'linkerArgs', 'fpcArgs', 'resources', 'flags', 'supportedOS']);
end;

function IsEntryFileField(const Field: string): Boolean;
begin
  Result := MatchesAny(Field, ['artifact.entry', 'subOverlay.entry']);
end;

function IsDirectoryListField(const Field: string): Boolean;
begin
  Result := MatchesAny(Field, ['build.unitPaths', 'build.includePaths', 'build.libraryPaths',
    'build.objectPaths', 'build.resourcePaths', 'build.excludePaths']);
end;

{ TManifestLine }

function TManifestLine.IsEntry: Boolean;
begin
  Result := (KeyName <> '') and not Tokens.IsSequenceItem;
end;

function TManifestLine.HasFlowValue: Boolean;
begin
  Result := IsYamlFlowCollection(Text, Tokens.Value);
end;

function TManifestLine.ScalarIn(const Span: TYamlSpan): string;
var
  Scalar: TYamlScalar;
begin
  Result := '';
  if Span.IsEmpty or IsYamlFlowCollection(Text, Span) then
    Exit;
  Scalar := DecodeYamlScalar(Text, Span);
  if not Scalar.Problem.Found then
    Result := Scalar.Text;
end;

function TManifestLine.ScalarValue: string;
begin
  Result := ScalarIn(Tokens.Value);
end;

function TManifestLine.ItemsIn(const Value: TYamlSpan): TYamlSpanArray;
var
  Flow: TYamlFlowTokens;
  I: Integer;
begin
  Result := nil;
  if Value.IsEmpty or (Text[Value.First] <> '[') then
    Exit;
  Flow := TokenizeYamlFlow(Text, Value);
  if Flow.Problem.Found then
    Exit;
  for I := 0 to High(Flow.Parts) do
    if not Flow.Parts[I].Trimmed(Text).IsEmpty then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Flow.Parts[I].Trimmed(Text);
    end;
end;

function TManifestLine.EntriesIn(const Value: TYamlSpan): TManifestFlowEntryArray;
var
  Parts: TYamlSpanArray;
  Key, EntryValue: TYamlSpan;
  I, ColonByte: Integer;
begin
  Result := nil;
  if Value.IsEmpty or (Text[Value.First] <> '{') then
    Exit;
  Parts := TokenizeYamlFlow(Text, Value).Parts;
  for I := 0 to High(Parts) do
    if SplitYamlKeyValue(Text, Parts[I], True, ColonByte, Key, EntryValue) then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)].KeyName := DecodeYamlScalar(Text, Key).Text;
      Result[High(Result)].Value := EntryValue;
    end;
end;

function TManifestLine.KeyOrContent: TYamlSpan;
begin
  if Tokens.ColonByte > 0 then
    Result := Tokens.Key
  else
    Result := Tokens.Content;
end;

function TManifestLine.RangeOf(const Span: TYamlSpan): TLspRange;
begin
  Result := TLspRange.SingleLine(Number, ByteIndexToUtf16Col(Text, Span.First),
    ByteIndexToUtf16Col(Text, Span.Last + 1));
end;

function TManifestLine.PositionAfter(LastByte: Integer): TLspPosition;
begin
  Result := TLspPosition.Create(Number, ByteIndexToUtf16Col(Text, LastByte + 1));
end;

{ TManifestSection }

class function TManifestSection.Create(const SectionKeys: TStringArray): TManifestSection;
var
  Kind: TArtifactKindClass;
begin
  Result := Default(TManifestSection);
  Result.Keys := SectionKeys;
  if Length(SectionKeys) = 0 then
    Result.Name := 'root'
  else if (SectionKeys[0] = 'template') or FindArtifactKind(SectionKeys[0], Kind) then
  begin
    Result.RootArtifact := SectionKeys[0];
    Result.IsOverlay := Result.FirstOwnKey > 1;
    Result.Name := Result.NameOfArtifactSection;
  end;
end;

function TManifestSection.FirstOwnKey: Integer;
begin
  Result := 1;
  if Length(Keys) < 2 then
    Exit;
  if Keys[1] = 'test' then
    Result := 2
  else if MatchesAny(Keys[1], ['targets', 'profiles']) then
    Result := 3;
end;

function TManifestSection.NameOfArtifactSection: string;
var
  First, Count: Integer;
  Key, SubKey, SubSubKey: string;
begin
  Result := '';
  First := FirstOwnKey;
  Count := Length(Keys) - First;
  if Count <= 0 then
  begin
    if Length(Keys) = 1 then
      Exit('artifact');
    if Length(Keys) = 2 then
      Exit(Keys[1]);
    Exit('subOverlay');
  end;

  Key := Keys[First];
  if Count = 1 then
  begin
    if MatchesAny(Key, ['toolchain', 'build', 'dependencies', 'windows']) then
      Result := Key
    else if IsListKey(Key) then
      Result := 'artifact.' + Key;
    Exit;
  end;

  SubKey := Keys[First + 1];
  if Count = 2 then
  begin
    if Key = 'dependencies' then
      Result := 'depMapping'
    else if (Key = 'build') and (SubKey = 'warnings') then
      Result := 'warnings'
    else if (Key = 'build') and IsListKey(SubKey) then
      Result := 'build.' + SubKey
    else if (Key = 'windows') and MatchesAny(SubKey, ['info', 'manifest', 'resources']) then
      Result := 'windows.' + SubKey;
    Exit;
  end;

  SubSubKey := Keys[First + 2];
  if Count > 3 then
    Exit;
  if (Key = 'build') and (SubKey = 'warnings') and (SubSubKey = 'suppress') then
    Result := 'warnings.suppress'
  else if (Key = 'dependencies') and MatchesAny(SubSubKey, ['unitPaths', 'includePaths']) then
    Result := 'depMapping.' + SubSubKey
  else if (Key = 'windows') and
          (((SubKey = 'info') and (SubSubKey = 'flags')) or
           ((SubKey = 'manifest') and (SubSubKey = 'supportedOS'))) then
    Result := 'windows.' + SubKey + '.' + SubSubKey;
end;

function TManifestSection.IsList: Boolean;
begin
  Result := (Pos('.', Name) > 0) and not MatchesAny(Name, ['windows.info', 'windows.manifest']);
end;

function TManifestSection.DependencyName: string;
var
  First: Integer;
begin
  First := FirstOwnKey;
  if (First + 1 < Length(Keys)) and (Keys[First] = 'dependencies') then
    Result := Keys[First + 1]
  else
    Result := '';
end;

function TManifestSection.Field(const Key: string): string;
begin
  if (Name = '') or (Key = '') then
    Result := Name
  else
    Result := Name + '.' + Key;
end;

{ TManifestDocument }

constructor TManifestDocument.Create(Source: TLspDocument; const ManifestPath: string);
var
  I: Integer;
begin
  inherited Create;
  if ManifestPath <> '' then
    FProjectDir := ExcludeTrailingPathDelimiter(ExtractFileDir(ExpandFileName(ManifestPath)));
  if Source <> nil then
    SetLength(FLines, Source.LineCount);
  for I := 0 to High(FLines) do
  begin
    FLines[I].Number := I;
    FLines[I].Text := Source.GetLineText(I);
    FLines[I].Tokens := TokenizeYamlLine(FLines[I].Text);
    if FLines[I].Tokens.HasKey then
      FLines[I].KeyName := DecodeYamlScalar(FLines[I].Text, FLines[I].Tokens.Key).Text;
    FLines[I].ParentLine := ParentLineAt(I, FLines[I].Tokens.Indent, FLines[I].Tokens.IsSequenceItem);
  end;
end;

function TManifestDocument.GetLine(Index: Integer): TManifestLine;
begin
  Result := FLines[Index];
end;

function TManifestDocument.GetLineCount: Integer;
begin
  Result := Length(FLines);
end;

function TManifestDocument.ParentLineAt(LineNo, Indent: Integer; AsItem: Boolean): Integer;

  function IsOpen(const Key: TManifestLine): Boolean;
  begin
    Result := (Key.Tokens.Indent < Indent) or
      (AsItem and (Key.Tokens.Indent = Indent) and IsListKey(Key.KeyName));
  end;

begin
  Result := LineNo - 1;
  while (Result >= 0) and not FLines[Result].IsEntry do
    Dec(Result);
  while (Result >= 0) and not IsOpen(FLines[Result]) do
    Result := FLines[Result].ParentLine;
end;

function TManifestDocument.SectionBelow(KeyLine: Integer): TManifestSection;
var
  Keys: TStringArray;
  Line, Depth: Integer;
begin
  Keys := nil;
  Depth := 0;
  Line := KeyLine;
  while Line >= 0 do
  begin
    Inc(Depth);
    Line := FLines[Line].ParentLine;
  end;
  SetLength(Keys, Depth);
  Line := KeyLine;
  while Line >= 0 do
  begin
    Dec(Depth);
    Keys[Depth] := FLines[Line].KeyName;
    Line := FLines[Line].ParentLine;
  end;
  Result := TManifestSection.Create(Keys);
end;

function TManifestDocument.SectionOf(const Line: TManifestLine): TManifestSection;
begin
  Result := SectionBelow(Line.ParentLine);
end;

function TManifestDocument.IsKeyOfMapping(LineNo, ParentLine, Indent: Integer): Boolean;
begin
  Result := FLines[LineNo].IsEntry and (FLines[LineNo].ParentLine = ParentLine) and
    (FLines[LineNo].Tokens.Indent = Indent);
end;

function TManifestDocument.KeysOfMapping(ParentLine, Indent, ExceptLine: Integer): TStringArray;
var
  I: Integer;
begin
  Result := nil;
  for I := ParentLine + 1 to High(FLines) do
    if (I <> ExceptLine) and IsKeyOfMapping(I, ParentLine, Indent) then
      AppendString(Result, FLines[I].KeyName);
end;

function TManifestDocument.FindSibling(const Entry: TManifestLine; const KeyName: string): Integer;
begin
  for Result := Entry.ParentLine + 1 to High(FLines) do
    if IsKeyOfMapping(Result, Entry.ParentLine, Entry.Tokens.Indent) and (FLines[Result].KeyName = KeyName) then
      Exit;
  Result := -1;
end;

function TManifestDocument.Lock: TLockFile;
begin
  if (not FLockLoaded) and (FProjectDir <> '') then
    try
      FLock := LoadLockFile(FProjectDir);
    except
      // An unreadable nik.lock gives no information here; 'nik build' reports it
      FLock := Default(TLockFile);
    end;
  FLockLoaded := True;
  Result := FLock;
end;

end.
