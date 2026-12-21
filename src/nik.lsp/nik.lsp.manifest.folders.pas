unit nik.lsp.manifest.folders;

{ The search-path lists of an open nik.yaml ('unitPaths' and its siblings): their entries, the 'excludePaths'
  next to them, and the texts about the folders a pattern adds or leaves out. }

interface

uses
  SysUtils, nik.lsp.manifest.document;

type
  { An entry of a list; a list in brackets has all of them on one line. }
  TManifestListItem = record
    Text: string;
    Line: Integer;
    LastByte: Integer; // with its closing quote
  end;
  TManifestListItemArray = array of TManifestListItem;

{ The items of the list under the key on line KeyLine; nil for -1. }
function ReadListItems(Doc: TManifestDocument; KeyLine: Integer): TManifestListItemArray;
function ItemTexts(const Items: TManifestListItemArray): TStringArray;
{ The excludePaths entries next to the search-path list whose key, item or list in brackets is on Line. }
function ExcludesBeside(Doc: TManifestDocument; const Line: TManifestLine): TStringArray;
{ False for a blank entry and for $reset, which name no folder. }
function NamesFolder(const Entry: string): Boolean;
{ The folders Entry alone adds to the search path after Excludes. }
function FoldersKept(const ProjectDir, Entry: string; const Excludes: TStringArray): TStringArray;

{ '1 folder', '19 folders'. }
function FolderCountText(Count: Integer): string;
{ Title, then the directories as a Markdown list, cut after 20. }
function FolderListMarkdown(const Title: string; const Dirs: TStringArray): string;
{ The hint of a pattern entry: the folders it adds to the search path after excludePaths ('→ 19 folders
  (1 excluded)'), 'no match' when it matches none. }
function PatternCaption(const Matched, Kept: TStringArray): string;
{ The folders a pattern adds to the search path and, below them, those excludePaths leaves out. Title gets the
  entry as written ('`src/**`' or '**`src/**`**'). }
function PatternMarkdown(const Title: string; const Matched, Kept: TStringArray): string;

implementation

uses
  nik.types, nik.yaml.lexer, nik.paths.patterns;

const
  { The most directories a hover or hint tooltip lists. }
  MaxListedFolders = 20;

procedure AddItem(var Items: TManifestListItemArray; const Line: TManifestLine; const Raw: TYamlSpan);
var
  Item: TManifestListItem;
begin
  Item.Text := DecodeYamlScalar(Line.Text, Raw).Text;
  Item.Line := Line.Number;
  Item.LastByte := Raw.Last;
  SetLength(Items, Length(Items) + 1);
  Items[High(Items)] := Item;
end;

function ReadListItems(Doc: TManifestDocument; KeyLine: Integer): TManifestListItemArray;
var
  Key: TManifestLine;
  Spans: TYamlSpanArray;
  I: Integer;
begin
  Result := nil;
  if KeyLine < 0 then
    Exit;
  Key := Doc[KeyLine];
  if not Key.Tokens.Value.IsEmpty then
  begin
    Spans := Key.ItemsIn(Key.Tokens.Value);
    for I := 0 to High(Spans) do
      AddItem(Result, Key, Spans[I]);
    Exit;
  end;
  for I := KeyLine + 1 to Doc.LineCount - 1 do
  begin
    if Doc[I].Tokens.IsBlank then
      Continue;
    if (not Doc[I].Tokens.IsSequenceItem) or (Doc[I].ParentLine <> KeyLine) then
      Break;
    if not Doc[I].Tokens.Item.IsEmpty then
      AddItem(Result, Doc[I], Doc[I].Tokens.Item);
  end;
end;

function ItemTexts(const Items: TManifestListItemArray): TStringArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(Items));
  for I := 0 to High(Items) do
    Result[I] := Items[I].Text;
end;

function ExcludesBeside(Doc: TManifestDocument; const Line: TManifestLine): TStringArray;
var
  Key: TManifestLine;
begin
  Key := Line;
  if Line.Tokens.IsSequenceItem and (Line.ParentLine >= 0) then
    Key := Doc[Line.ParentLine];
  Result := ItemTexts(ReadListItems(Doc, Doc.FindSibling(Key, 'excludePaths')));
end;

function NamesFolder(const Entry: string): Boolean;
begin
  Result := (Trim(Entry) <> '') and not SameText(Trim(Entry), '$reset');
end;

function FoldersKept(const ProjectDir, Entry: string; const Excludes: TStringArray): TStringArray;
var
  Entries: TStringArray;
begin
  Entries := nil;
  AppendString(Entries, Entry);
  Result := ExpandSearchPaths(ProjectDir, Entries, Excludes).Paths;
end;

function FolderCountText(Count: Integer): string;
begin
  Result := IntToStr(Count) + ' folders';
  if Count = 1 then
    Result := '1 folder';
end;

function FolderListMarkdown(const Title: string; const Dirs: TStringArray): string;
var
  I: Integer;
begin
  Result := Title;
  for I := 0 to High(Dirs) do
  begin
    if I = MaxListedFolders then
      Exit(Result + #10'- … and ' + IntToStr(Length(Dirs) - MaxListedFolders) + ' more');
    Result := Result + #10'- `' + Dirs[I] + '`';
  end;
end;

{ The directories of Matched that are not in Kept: what excludePaths leaves out of a pattern's result. }
function LeftOutFolders(const Matched, Kept: TStringArray): TStringArray;
var
  I: Integer;
begin
  Result := nil;
  for I := 0 to High(Matched) do
    if not MatchesAny(Matched[I], Kept) then
      AppendString(Result, Matched[I]);
end;

function PatternCaption(const Matched, Kept: TStringArray): string;
begin
  if Length(Matched) = 0 then
    Exit('no match');
  Result := '→ ' + FolderCountText(Length(Kept));
  if Length(Matched) > Length(Kept) then
    Result := Result + ' (' + IntToStr(Length(Matched) - Length(Kept)) + ' excluded)';
end;

function PatternMarkdown(const Title: string; const Matched, Kept: TStringArray): string;
var
  LeftOut: TStringArray;
begin
  if Length(Matched) = 0 then
    Exit(Title + ' matches no directory.');
  Result := FolderListMarkdown(Title + ' adds ' + FolderCountText(Length(Kept)) + ':', Kept);
  LeftOut := LeftOutFolders(Matched, Kept);
  if Length(LeftOut) > 0 then
    Result := Result + #10#10 + FolderListMarkdown('Left out by `excludePaths`:', LeftOut);
end;

end.
