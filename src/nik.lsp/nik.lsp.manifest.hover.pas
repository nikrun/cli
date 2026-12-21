unit nik.lsp.manifest.hover;

{ Hover over keys and values of nik.yaml. }

interface

uses
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.lsp.documents;

function ResolveManifestHover(const ManifestPath: string; Source: TLspDocument;
  const Position: TLspPosition): TLspHover;

implementation

uses
  SysUtils, nik.paths, nik.paths.patterns, nik.sdk, nik.manifest.schema, nik.lsp.manifest.document,
  nik.lsp.manifest.cursor, nik.lsp.manifest.keys, nik.lsp.manifest.sdk, nik.lsp.manifest.dependencies,
  nik.lsp.manifest.folders;

const
  DependencyAliasText =
    'Local dependency identifier in `nik.yaml`. Maps to a `./` / `../` local path/archive, ' +
    'a `https://...@<semver|commit|branch|tag>` Git repository, or a ' +
    '`{ url, version, rev, branch, tag, path, subpath }` mapping.';

{ Text and, below it, Extra when there is one. }
function WithExtra(const Text, Extra: string): string;
begin
  Result := Text;
  if Extra <> '' then
    Result := Result + #10#10 + Extra;
end;

{ '' for a text that is no version. }
function SdkStatusMarkdown(const Version: string): string;
var
  Candidate: TSdkVersionCandidate;
begin
  if not IsExactFpcVersion(Version) then
    Exit('');
  FindSdkVersion(CollectSdkVersions, Version, Candidate);
  Result := Candidate.StatusMarkdown;
end;

function KeyHover(Doc: TManifestDocument; const Cursor: TManifestCursor): string;
var
  Specs: TManifestKeySpecArray;
  I: Integer;
begin
  Result := '';
  if Cursor.Section.Name = 'dependencies' then
    Exit(WithExtra('**`' + Cursor.Token + '`** — *dependency alias*' + #10#10 + DependencyAliasText,
      DescribeDependency(Doc, Cursor.Line.Number)));
  Specs := KeysAllowedIn(Cursor.Section);
  for I := 0 to High(Specs) do
    if Specs[I].Name = Cursor.Token then
    begin
      Result := KeyMarkdown(Specs[I]);
      if Cursor.Field = 'toolchain.fpc' then
        Result := WithExtra(Result, SdkStatusMarkdown(Cursor.Line.ScalarValue));
      Exit;
    end;
  if Cursor.Section.Name = 'profiles' then
    Result := '**`' + Cursor.Token + '`** — *custom build profile*' + #10#10 +
      'Named profile overlay selectable via `nik build -p ' + Cursor.Token +
      '` or `Nikrun: Select Active Profile` in `nikrun.nikrun`.';
end;

{ An entry of a search-path list that is a pattern: the folders behind it. }
function PatternHover(Doc: TManifestDocument; const Cursor: TManifestCursor): string;
var
  Matched: TStringArray;
  Title: string;
begin
  Title := '**`' + Cursor.Token + '`**';
  Matched := MatchSearchPathPattern(Doc.ProjectDir, Cursor.Token);
  if Cursor.Field <> 'build.excludePaths' then
    Result := PatternMarkdown(Title, Matched,
      FoldersKept(Doc.ProjectDir, Cursor.Token, ExcludesBeside(Doc, Cursor.Line)))
  else if Length(Matched) = 0 then
    Result := Title + ' matches no directory.'
  else
    Result := FolderListMarkdown(Title + ' leaves out ' + FolderCountText(Length(Matched)) +
      ', with everything below them:', Matched);
end;

function PathHover(Doc: TManifestDocument; const Cursor: TManifestCursor): string;
var
  Path, State: string;
begin
  if IsDirectoryListField(Cursor.Field) and IsSearchPathPattern(Cursor.Token) then
    Exit(PatternHover(Doc, Cursor));
  Path := ResolveRelativePath(Doc.ProjectDir, Cursor.Token);
  State := 'not found on disk';
  if DirectoryExists(Path) then
    State := 'exists'
  else if FileExists(Path) then
  begin
    State := 'exists';
    if IsDirectoryListField(Cursor.Field) then
      State := 'file, expected directory';
  end;
  Result := '**`' + Cursor.Token + '`**' + #10#10 +
    '- **Resolved path:** `' + NormalizeForwardSlashes(Path) + '` *(' + State + ')*';
end;

{ One of the fixed values of a field: a mode, a mode switch, a check. }
function EnumHover(const Cursor: TManifestCursor): string;
var
  Specs: TManifestEnumSpecArray;
  I: Integer;
begin
  Specs := ManifestFieldEnumSpecs(Cursor.Field, True);
  for I := 0 to High(Specs) do
    if SameText(Specs[I].Value, Cursor.Token) then
      Exit('**`' + Specs[I].Value + '`** — `' + Specs[I].Detail + '`' + #10#10 + Specs[I].Documentation);
  Result := '';
end;

function NamesPath(Doc: TManifestDocument; const Cursor: TManifestCursor): Boolean;
begin
  Result := (Doc.ProjectDir <> '') and (Cursor.Token <> '$reset') and
    (IsEntryFileField(Cursor.Field) or IsDirectoryListField(Cursor.Field) or
     (Cursor.Field = 'depMapping.path'));
end;

function ValueHover(Doc: TManifestDocument; const Cursor: TManifestCursor): string;
begin
  Result := '';
  if Cursor.TokenIsInvalid then
    Exit;
  if Cursor.Field = 'toolchain.fpc' then
  begin
    Result := SdkStatusMarkdown(Cursor.Token);
    if Result <> '' then
      Result := '**Free Pascal `' + Cursor.Token + '`**' + #10#10 + Result;
  end
  else if NamesPath(Doc, Cursor) then
    Result := PathHover(Doc, Cursor)
  else if Cursor.Section.Name = 'dependencies' then
  begin
    Result := DescribeDependency(Doc, Cursor.Line.Number);
    if Result <> '' then
      Result := '**Dependency `' + Cursor.Line.KeyName + '`**' + #10#10 + Result;
  end
  else
    Result := EnumHover(Cursor);
end;

function ResolveManifestHover(const ManifestPath: string; Source: TLspDocument;
  const Position: TLspPosition): TLspHover;
var
  Doc: TManifestDocument;
  Cursor: TManifestCursor;
begin
  Result := Default(TLspHover);
  Doc := TManifestDocument.Create(Source, ManifestPath);
  try
    Cursor := LocateManifestCursor(Doc, Position);
    if (Cursor.Role = mcrNone) or (Cursor.Token = '') then
      Exit;
    if Cursor.Role = mcrKey then
      Result.Markdown := KeyHover(Doc, Cursor)
    else
      Result.Markdown := ValueHover(Doc, Cursor);
    Result.HasValue := Result.Markdown <> '';
    Result.HasRange := Result.HasValue;
    if Result.HasRange then
      Result.Range := Cursor.TokenRange;
  finally
    Doc.Free;
  end;
end;

end.
