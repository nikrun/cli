unit nik.lsp.manifest.definition;

{ Go to definition in nik.yaml: the entry file, and nik.yaml of a local or fetched dependency. }

interface

uses
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.lsp.documents;

function ResolveManifestDefinitions(const ManifestPath: string; Source: TLspDocument;
  const Position: TLspPosition): TLspLocationArray;

implementation

uses
  SysUtils, nik.paths, nik.protocol.rpc.uri, nik.lsp.manifest.document, nik.lsp.manifest.cursor,
  nik.lsp.manifest.dependencies;

{ The file the value at the cursor leads to, '' when there is none. }
function TargetFile(Doc: TManifestDocument; const Cursor: TManifestCursor): string;
var
  Path, Url: string;
  IsRemote: Boolean;
begin
  Result := '';
  IsRemote := Pos('://', Cursor.Token) > 0;
  if (Cursor.Field = 'depMapping.url') or ((Cursor.Section.Name = 'dependencies') and IsRemote) then
  begin
    Url := UrlWithoutVersion(Cursor.Token);
    if Url = '' then
      Url := Cursor.Token;
    Exit(CachedManifestOf(Doc, Url));
  end;

  Path := ResolveRelativePath(Doc.ProjectDir, Cursor.Token);
  if (Cursor.Field = 'depMapping.path') or (Cursor.Section.Name = 'dependencies') then
  begin
    if DirectoryExists(Path) then
      Result := ManifestInDir(Path);
  end
  else if not IsEntryFileField(Cursor.Field) then
    Exit;
  if (Result = '') and FileExists(Path) then
    Result := Path;
end;

function ResolveManifestDefinitions(const ManifestPath: string; Source: TLspDocument;
  const Position: TLspPosition): TLspLocationArray;
var
  Doc: TManifestDocument;
  Cursor: TManifestCursor;
  Target: string;
begin
  Result := nil;
  Doc := TManifestDocument.Create(Source, ManifestPath);
  try
    if Doc.ProjectDir = '' then
      Exit;
    Cursor := LocateManifestCursor(Doc, Position);
    if (Cursor.Role <> mcrValue) or (Cursor.Token = '') or Cursor.TokenIsInvalid then
      Exit;
    Target := TargetFile(Doc, Cursor);
    if Target = '' then
      Exit;
    SetLength(Result, 1);
    Result[0] := TLspLocation.Create(FilePathToUri(Target), TLspRange.SingleLine(0, 0, 0));
  finally
    Doc.Free;
  end;
end;

end.
