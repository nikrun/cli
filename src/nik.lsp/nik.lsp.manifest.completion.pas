unit nik.lsp.manifest.completion;

{ Completion of keys and values in nik.yaml. }

interface

uses
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.lsp.documents;

function ResolveManifestCompletions(const ManifestPath: string; Source: TLspDocument;
  const Position: TLspPosition; const TriggerChar: string): TLspCompletionList;

implementation

uses
  SysUtils, nik.manifest.schema, nik.yaml.lexer, nik.lsp.manifest.document, nik.lsp.manifest.cursor,
  nik.lsp.manifest.keys, nik.lsp.manifest.sdk, nik.lsp.manifest.paths;

{ Appends Item, which writes Text in place of the token at the cursor. }
procedure AddItem(var List: TLspCompletionList; var Item: TLspCompletionItem; const Cursor: TManifestCursor;
  const Text: string);
begin
  Item.FilterText := Item.LabelText;
  Item.HasTextEdit := True;
  Item.TextEdit := TLspTextEdit.Create(Cursor.TokenRange, Text);
  SetLength(List.Items, Length(List.Items) + 1);
  List.Items[High(List.Items)] := Item;
end;

{ A document has one artifact. }
function IsSecondArtifact(const Cursor: TManifestCursor; const Key: string): Boolean;
begin
  Result := (Cursor.Section.Name = 'root') and MatchesAny(Key, ['program', 'library', 'package']) and
    (MatchesAny('program', Cursor.ExistingKeys) or MatchesAny('library', Cursor.ExistingKeys) or
     MatchesAny('package', Cursor.ExistingKeys));
end;

procedure AddKeys(var List: TLspCompletionList; const Cursor: TManifestCursor);
var
  Specs: TManifestKeySpecArray;
  Item: TLspCompletionItem;
  Text: string;
  I: Integer;
begin
  Specs := KeysAllowedIn(Cursor.Section);
  for I := 0 to High(Specs) do
  begin
    if MatchesAny(Specs[I].Name, Cursor.ExistingKeys) or IsSecondArtifact(Cursor, Specs[I].Name) then
      Continue;
    Item := Default(TLspCompletionItem);
    Item.LabelText := Specs[I].Name;
    Item.Kind := lcikProperty;
    if Specs[I].ValueKind = mvkMapping then
      Item.Kind := lcikModule;
    Item.Detail := Specs[I].TypeLabel;
    if Specs[I].FpcFlagLabel <> '' then
      Item.Detail := Item.Detail + ' (' + Specs[I].FpcFlagLabel + ')';
    Item.DocumentationMarkdown := KeyMarkdown(Specs[I]);
    Item.SortText := Format('%.2d_%s', [I, Specs[I].Name]);

    Text := Specs[I].Name;
    if Cursor.IsNewKey and (Cursor.Quoting = yqNone) then
    begin
      Text := Text + ':';
      if Specs[I].ValueKind = mvkScalar then
        Text := Text + ' ';
    end;
    AddItem(List, Item, Cursor, Text);
  end;
end;

procedure AddSdkVersions(var List: TLspCompletionList; const Cursor: TManifestCursor);
var
  Candidates: TSdkVersionCandidateArray;
  Item: TLspCompletionItem;
  I: Integer;
begin
  Candidates := CollectSdkVersions;
  for I := 0 to High(Candidates) do
  begin
    Item := Default(TLspCompletionItem);
    Item.LabelText := Candidates[I].Version;
    Item.Kind := lcikValue;
    Item.Detail := Candidates[I].Detail;
    Item.DocumentationMarkdown := '**Free Pascal `' + Candidates[I].Version + '`**' + #10#10 +
      Candidates[I].StatusMarkdown;
    Item.SortText := Format('%.2d_%s', [I, Candidates[I].Version]);
    AddItem(List, Item, Cursor, Candidates[I].Version);
  end;
end;

{ An overlay list may start with $reset, which YAML wants quoted. }
procedure AddReset(var List: TLspCompletionList; const Cursor: TManifestCursor;
  const Detail, Documentation, SortText: string);
var
  Item: TLspCompletionItem;
begin
  Item := Default(TLspCompletionItem);
  Item.LabelText := '$reset';
  Item.Kind := lcikKeyword;
  Item.Detail := Detail;
  Item.DocumentationMarkdown := Documentation;
  Item.SortText := SortText;
  if Cursor.Quoting = yqNone then
    AddItem(List, Item, Cursor, '"$reset"')
  else
    AddItem(List, Item, Cursor, '$reset');
end;

{ The fixed values of a field: modes, mode switches, checks, true and false. }
procedure AddEnumValues(var List: TLspCompletionList; const Cursor: TManifestCursor);
var
  Specs: TManifestEnumSpecArray;
  Item: TLspCompletionItem;
  SortText: string;
  I: Integer;
begin
  Specs := ManifestFieldEnumSpecs(Cursor.Field, Cursor.Section.IsOverlay and Cursor.IsFirstItem);
  for I := 0 to High(Specs) do
  begin
    SortText := Format('%.2d_%s', [I, Specs[I].Value]);
    if Specs[I].Value = '$reset' then
    begin
      AddReset(List, Cursor, Specs[I].Detail, Specs[I].Documentation, SortText);
      Continue;
    end;
    Item := Default(TLspCompletionItem);
    Item.LabelText := Specs[I].Value;
    Item.Kind := lcikEnumMember;
    Item.Detail := Specs[I].Detail;
    Item.DocumentationMarkdown := Specs[I].Documentation;
    Item.SortText := SortText;
    AddItem(List, Item, Cursor, Specs[I].Value);
  end;
end;

{ Fills List for a field that names a file or directory; False for any other field. }
function TryAddPaths(var List: TLspCompletionList; Doc: TManifestDocument; const Cursor: TManifestCursor;
  const TriggerChar: string): Boolean;

  procedure Add(Target: TManifestPathTarget; const Extensions: array of string);
  begin
    AddPathCompletions(List, Doc.ProjectDir, Cursor, Target, Extensions);
  end;

begin
  Result := True;
  if Cursor.Role = mcrItem then
  begin
    if IsDirectoryListField(Cursor.Field) then
    begin
      Add(mptDirectory, []);
      if Cursor.Section.IsOverlay and Cursor.IsFirstItem and (TriggerChar <> '/') then
        AddReset(List, Cursor, 'Overlay list reset',
          'Clears inherited directories before appending subsequent paths.', '99_$reset');
    end
    else if Cursor.Field = 'windows.resources' then
      Add(mptFile, ['.rc', '.res'])
    else
      Result := False;
  end
  else if IsEntryFileField(Cursor.Field) then
    Add(mptPascalSource, [])
  else if Cursor.Field = 'windows.icon' then
    Add(mptFile, ['.ico'])
  else if Cursor.Field = 'windows.manifest.file' then
    Add(mptFile, ['.manifest', '.xml'])
  else if Cursor.Field = 'depMapping.path' then
    Add(mptPackage, [])
  else if (Cursor.Section.Name = 'dependencies') and ((Cursor.Token = '') or (Cursor.Token[1] = '.')) then
    Add(mptDotPackage, [])
  else
    Result := False;
end;

procedure AddValues(var List: TLspCompletionList; Doc: TManifestDocument; const Cursor: TManifestCursor;
  const TriggerChar: string);
begin
  if (Cursor.Role = mcrValue) and (Cursor.Field = 'toolchain.fpc') then
  begin
    if TriggerChar <> '/' then
      AddSdkVersions(List, Cursor);
  end
  else if not TryAddPaths(List, Doc, Cursor, TriggerChar) then
    if not MatchesAny(TriggerChar, ['/', '.']) then
      AddEnumValues(List, Cursor);
end;

function ResolveManifestCompletions(const ManifestPath: string; Source: TLspDocument;
  const Position: TLspPosition; const TriggerChar: string): TLspCompletionList;
var
  Doc: TManifestDocument;
  Cursor: TManifestCursor;
begin
  Result := Default(TLspCompletionList);
  if MatchesAny(TriggerChar, [':', '@']) then
    Exit;
  Doc := TManifestDocument.Create(Source, ManifestPath);
  try
    Cursor := LocateManifestCursor(Doc, Position);
    if (Cursor.Role = mcrNone) or ((TriggerChar = ' ') and not Cursor.AfterDelimiter) then
      Exit;
    if Cursor.Role <> mcrKey then
      AddValues(Result, Doc, Cursor, TriggerChar)
    else if not MatchesAny(TriggerChar, ['/', '.']) then
      AddKeys(Result, Cursor);
  finally
    Doc.Free;
  end;
end;

end.
