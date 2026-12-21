unit nik.lsp.manifest.hints;

{ Inlay hints in nik.yaml: whether the SDK is installed, what nik.lock pinned for a dependency, and how many
  folders the patterns of a search-path list add or leave out. }

interface

uses
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.lsp.documents;

function BuildManifestInlayHints(const ManifestPath: string; Source: TLspDocument;
  const Range: TLspRange): TLspInlayHintArray;

implementation

uses
  SysUtils, nik.sdk, nik.paths.patterns, nik.lsp.manifest.document, nik.lsp.manifest.sdk,
  nik.lsp.manifest.dependencies, nik.lsp.manifest.folders;

type
  TManifestHintBuilder = class
  private
    FDoc: TManifestDocument;
    FRange: TLspRange;
    FHints: TLspInlayHintArray;
    FSdksLoaded: Boolean;
    FSdks: TSdkVersionCandidateArray;
    { Behind the byte LastByte of line LineNo, when that is in the range the client asked for. }
    procedure Add(LineNo, LastByte: Integer; const Caption, Tooltip: string);
    procedure AddSdkHint(const Line: TManifestLine);
    procedure AddDependencyHint(const Line: TManifestLine);
    procedure AddValueHint(const Line: TManifestLine);
    procedure AddExcludeHints(const Key: TManifestLine);
    procedure AddPatternHint(const Item: TManifestListItem; const Excludes: TStringArray);
    procedure AddSearchPathHints(const Key: TManifestLine);
    procedure AddFolderHints(const Key: TManifestLine);
  public
    constructor Create(Doc: TManifestDocument; const Range: TLspRange);
    procedure Run;
    property Hints: TLspInlayHintArray read FHints;
  end;

constructor TManifestHintBuilder.Create(Doc: TManifestDocument; const Range: TLspRange);
begin
  inherited Create;
  FDoc := Doc;
  FRange := Range;
end;

procedure TManifestHintBuilder.Add(LineNo, LastByte: Integer; const Caption, Tooltip: string);
var
  Hint: TLspInlayHint;
begin
  Hint := Default(TLspInlayHint);
  Hint.Position := FDoc[LineNo].PositionAfter(LastByte);
  if (LineNo < FRange.StartPos.Line) or (LineNo > FRange.EndPos.Line) or
     ((LineNo = FRange.StartPos.Line) and (Hint.Position.Character < FRange.StartPos.Character)) or
     ((LineNo = FRange.EndPos.Line) and (Hint.Position.Character > FRange.EndPos.Character)) then
    Exit;
  Hint.LabelText := Caption;
  Hint.Kind := lihkUnspecified;
  Hint.PaddingLeft := True;
  Hint.TooltipMarkdown := Tooltip;
  SetLength(FHints, Length(FHints) + 1);
  FHints[High(FHints)] := Hint;
end;

procedure TManifestHintBuilder.AddSdkHint(const Line: TManifestLine);
var
  Version, Caption, Tooltip: string;
  Candidate: TSdkVersionCandidate;
begin
  Version := Line.ScalarValue;
  if not IsExactFpcVersion(Version) then
    Exit;
  if not FSdksLoaded then
    FSdks := CollectSdkVersions;
  FSdksLoaded := True;

  Caption := 'not installed';
  Tooltip := 'Run `nik sdk install ' + Version + '` or `nik build`.';
  if FindSdkVersion(FSdks, Version, Candidate) then
    Tooltip := Candidate.StatusMarkdown;
  if Candidate.HasInstalled then
  begin
    Caption := 'installed';
    if Candidate.Installed.Manifest.HostTriplet <> '' then
      Caption := Caption + ' (' + Candidate.Installed.Manifest.HostTriplet + ')';
  end;
  Add(Line.Number, Line.Tokens.Content.Last, Caption, Tooltip);
end;

procedure TManifestHintBuilder.AddDependencyHint(const Line: TManifestLine);
var
  Caption, Tooltip: string;
begin
  if TryDependencyHint(FDoc, Line.Number, Caption, Tooltip) then
    Add(Line.Number, Line.Tokens.Content.Last, Caption, Tooltip);
end;

procedure TManifestHintBuilder.AddValueHint(const Line: TManifestLine);
var
  Section: TManifestSection;
begin
  Section := FDoc.SectionOf(Line);
  if Section.Field(Line.KeyName) = 'toolchain.fpc' then
    AddSdkHint(Line)
  else if (Section.Name = 'dependencies') or
          ((Section.Name = 'depMapping') and
           ((Line.KeyName = 'path') or ((Line.KeyName = 'url') and (Pos('://', Line.ScalarValue) > 0)))) then
    AddDependencyHint(Line);
end;

{ '− 2 folders': what an entry takes out of the pattern results of the lists next to it. }
procedure TManifestHintBuilder.AddExcludeHints(const Key: TManifestLine);
const
  PathListKeys: array[0..4] of string = ('unitPaths', 'includePaths', 'libraryPaths', 'objectPaths',
    'resourcePaths');
var
  Excludes: TManifestListItemArray;
  Entries: TStringArray;
  Expansion: TSearchPathExpansion;
  Removed: array of Integer;
  Entry: string;
  I, K: Integer;
begin
  Excludes := ReadListItems(FDoc, Key.Number);
  Removed := nil;
  SetLength(Removed, Length(Excludes));
  for I := 0 to High(PathListKeys) do
  begin
    Entries := ItemTexts(ReadListItems(FDoc, FDoc.FindSibling(Key, PathListKeys[I])));
    if Length(Entries) = 0 then
      Continue;
    Expansion := ExpandSearchPaths(FDoc.ProjectDir, Entries, ItemTexts(Excludes));
    for K := 0 to High(Excludes) do
      Inc(Removed[K], Expansion.Excluded[K]);
  end;

  // A literal entry obviously leaves out its folder: only a pattern gets a count, every entry the warning
  for K := 0 to High(Excludes) do
  begin
    Entry := Excludes[K].Text;
    if not NamesFolder(Entry) then
      Continue;
    if Removed[K] = 0 then
      Add(Excludes[K].Line, Excludes[K].LastByte, 'leaves out nothing',
        '`' + Entry + '` leaves out no directory found by a pattern.')
    else if IsSearchPathPattern(Entry) then
      Add(Excludes[K].Line, Excludes[K].LastByte, '− ' + FolderCountText(Removed[K]),
        FolderListMarkdown('`' + Entry + '` leaves out, with everything below them:',
          MatchSearchPathPattern(FDoc.ProjectDir, Entry)));
  end;
end;

{ '→ 19 folders (1 excluded)' behind a pattern: what reaches the compiler after excludePaths. A literal search
  path gets none. }
procedure TManifestHintBuilder.AddPatternHint(const Item: TManifestListItem; const Excludes: TStringArray);
var
  Matched, Kept: TStringArray;
begin
  if not (NamesFolder(Item.Text) and IsSearchPathPattern(Item.Text)) then
    Exit;
  Matched := MatchSearchPathPattern(FDoc.ProjectDir, Item.Text);
  Kept := FoldersKept(FDoc.ProjectDir, Item.Text, Excludes);
  Add(Item.Line, Item.LastByte, PatternCaption(Matched, Kept),
    PatternMarkdown('`' + Item.Text + '`', Matched, Kept));
end;

procedure TManifestHintBuilder.AddSearchPathHints(const Key: TManifestLine);
var
  Items: TManifestListItemArray;
  Excludes, Dirs: TStringArray;
  HasPattern: Boolean;
  I: Integer;
begin
  Items := ReadListItems(FDoc, Key.Number);
  Excludes := ExcludesBeside(FDoc, Key);
  HasPattern := False;
  for I := 0 to High(Items) do
  begin
    AddPatternHint(Items[I], Excludes);
    HasPattern := HasPattern or IsSearchPathPattern(Items[I].Text);
  end;
  // A list of one entry already has its hint
  if (not HasPattern) or (Length(Items) <= 1) then
    Exit;
  Dirs := ExpandSearchPaths(FDoc.ProjectDir, ItemTexts(Items), Excludes).Paths;
  Add(Key.Number, Key.Tokens.Content.Last, '= ' + FolderCountText(Length(Dirs)),
    FolderListMarkdown('The search directories of this list, after `excludePaths`:', Dirs));
end;

procedure TManifestHintBuilder.AddFolderHints(const Key: TManifestLine);
var
  Field: string;
begin
  Field := FDoc.SectionOf(Key).Field(Key.KeyName);
  if Field = 'build.excludePaths' then
    AddExcludeHints(Key)
  else if IsDirectoryListField(Field) then
    AddSearchPathHints(Key);
end;

procedure TManifestHintBuilder.Run;
var
  I: Integer;
begin
  for I := 0 to FDoc.LineCount - 1 do
    if (I >= FRange.StartPos.Line) and (I <= FRange.EndPos.Line) and FDoc[I].IsEntry and
       not FDoc[I].Tokens.Value.IsEmpty then
      AddValueHint(FDoc[I]);
  if (FDoc.ProjectDir = '') or not DirectoryExists(FDoc.ProjectDir) then
    Exit;
  for I := 0 to FDoc.LineCount - 1 do
    if FDoc[I].IsEntry then
      AddFolderHints(FDoc[I]);
end;

function BuildManifestInlayHints(const ManifestPath: string; Source: TLspDocument;
  const Range: TLspRange): TLspInlayHintArray;
var
  Doc: TManifestDocument;
  Builder: TManifestHintBuilder;
begin
  Builder := nil;
  Doc := TManifestDocument.Create(Source, ManifestPath);
  try
    Builder := TManifestHintBuilder.Create(Doc, Range);
    Builder.Run;
    Result := Builder.Hints;
  finally
    Builder.Free;
    Doc.Free;
  end;
end;

end.
