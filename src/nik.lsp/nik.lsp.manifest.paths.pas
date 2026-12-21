unit nik.lsp.manifest.paths;

{ Completion of the files and directories a value of nik.yaml can name, relative to the project. }

interface

uses
  nik.types, nik.protocol.rpc.lsp.types, nik.lsp.manifest.cursor;

type
  TManifestPathTarget = (
    mptDirectory,
    mptPascalSource,  // an entry file; the directories are steps on the way to it
    mptPackage,       // a local package: a directory or an archive
    mptDotPackage,    // the same, written with './' as a compact dependency needs it
    mptFile           // a file with one of the given extensions
  );

{ Adds the entries of the directory typed so far to List, at most 80; List is incomplete when there are more. }
procedure AddPathCompletions(var List: TLspCompletionList; const ProjectDir: string;
  const Cursor: TManifestCursor; Target: TManifestPathTarget; const Extensions: array of string);
{ Appends Item to List with Value as what it writes at the cursor: escaped for the quotes around it, quoted when
  it is no plain value. }
procedure AddValueCompletion(var List: TLspCompletionList; var Item: TLspCompletionItem;
  const Cursor: TManifestCursor; const Value: string);

implementation

uses
  SysUtils, nik.paths, nik.archive, nik.yaml, nik.yaml.lexer, nik.lsp.manifest.document;

const
  MaxPathItems = 80;

procedure AddValueCompletion(var List: TLspCompletionList; var Item: TLspCompletionItem;
  const Cursor: TManifestCursor; const Value: string);
begin
  Item.HasTextEdit := True;
  // The client filters by the text it finds in the document, so the filter is escaped like that
  Item.FilterText := YamlEscape(Value, Cursor.Quoting);
  if Cursor.Quoting = yqNone then
    Item.TextEdit := TLspTextEdit.Create(Cursor.TokenRange, YamlScalar(Value, False, Cursor.TokenInFlow))
  else
    Item.TextEdit := TLspTextEdit.Create(Cursor.TokenRange, Item.FilterText);
  SetLength(List.Items, Length(List.Items) + 1);
  List.Items[High(List.Items)] := Item;
end;

type
  TPathCompleter = class
  private
    FCursor: TManifestCursor;
    FTarget: TManifestPathTarget;
    FExtensions: TStringArray;
    FPrefix: string;    // the directory typed so far with its '/', '' for the project
    FSearchDir: string;
    FList: TLspCompletionList;
    procedure Add(const Path: string; Kind: TLspCompletionItemKind; const Detail, SortGroup: string);
    procedure AddDirectory(const Name: string);
    procedure AddFile(const Name: string);
    procedure AddSourcesIn(const Name: string);
    { Name behind the typed directory, or behind './' when the value has to start with it. }
    function PathOf(const Name: string): string;
  public
    constructor Create(const ProjectDir: string; const Cursor: TManifestCursor; Target: TManifestPathTarget);
    procedure Run;
  end;

function IsSkippedDirectory(const Name: string): Boolean;
begin
  Result := (Name = '') or (Name[1] = '.') or SameText(Name, 'node_modules') or SameText(Name, 'dist');
end;

constructor TPathCompleter.Create(const ProjectDir: string; const Cursor: TManifestCursor;
  Target: TManifestPathTarget);
var
  Typed: string;
  I: Integer;
begin
  inherited Create;
  FCursor := Cursor;
  FTarget := Target;
  FSearchDir := ProjectDir;
  Typed := NormalizeForwardSlashes(Cursor.Token);
  for I := Length(Typed) downto 1 do
    if Typed[I] = '/' then
    begin
      FPrefix := Copy(Typed, 1, I);
      FSearchDir := ResolveRelativePath(ProjectDir, Copy(Typed, 1, I - 1));
      Break;
    end;
end;

function TPathCompleter.PathOf(const Name: string): string;
begin
  if (FTarget = mptDotPackage) and (FPrefix = '') then
    Result := './' + Name
  else
    Result := FPrefix + Name;
end;

procedure TPathCompleter.Add(const Path: string; Kind: TLspCompletionItemKind; const Detail, SortGroup: string);
var
  Item: TLspCompletionItem;
begin
  if Length(FList.Items) >= MaxPathItems then
  begin
    // The client asks again as the user types instead of filtering a list that misses entries
    FList.IsIncomplete := True;
    Exit;
  end;
  Item := Default(TLspCompletionItem);
  Item.LabelText := Path;
  Item.Kind := Kind;
  Item.Detail := Detail;
  Item.SortText := SortGroup + '_' + LowerCase(Path);
  AddValueCompletion(FList, Item, FCursor, Path);
end;

{ The sources in a directory of the project: 'src/main.pas' is offered right after 'entry: '. }
procedure TPathCompleter.AddSourcesIn(const Name: string);
var
  Found: TSearchRec;
begin
  if FindFirst(JoinPath(JoinPath(FSearchDir, Name), AllFilesMask), faAnyFile, Found) = 0 then
    try
      repeat
        if ((Found.Attr and faDirectory) = 0) and IsPascalSourceFile(Found.Name) then
          Add(Name + '/' + Found.Name, lcikFile, 'Pascal entry source', '00');
      until FindNext(Found) <> 0;
    finally
      FindClose(Found);
    end;
end;

procedure TPathCompleter.AddDirectory(const Name: string);
begin
  if IsSkippedDirectory(Name) then
    Exit;
  if (FTarget = mptPascalSource) and (FPrefix = '') then
    AddSourcesIn(Name);
  if FTarget in [mptPascalSource, mptFile] then
    Add(FPrefix + Name + '/', lcikFolder, 'directory', '02')
  else if ManifestInDir(JoinPath(FSearchDir, Name)) <> '' then
    Add(PathOf(Name), lcikFolder, 'local Nikrun package', '00')
  else
    Add(PathOf(Name), lcikFolder, 'directory', '01');
end;

procedure TPathCompleter.AddFile(const Name: string);
begin
  if (FTarget = mptPascalSource) and IsPascalSourceFile(Name) then
    Add(FPrefix + Name, lcikFile, 'Pascal entry source', '01')
  else if (FTarget in [mptPackage, mptDotPackage]) and IsSupportedArchivePath(Name) then
    Add(PathOf(Name), lcikFile, 'package archive', '01')
  else if (FTarget = mptFile) and MatchesAny(LowerCase(ExtractFileExt(Name)), FExtensions) then
    Add(FPrefix + Name, lcikFile, 'file', '01');
end;

procedure TPathCompleter.Run;
var
  Found: TSearchRec;
begin
  if not DirectoryExists(FSearchDir) then
    Exit;
  if FindFirst(JoinPath(FSearchDir, AllFilesMask), faAnyFile, Found) = 0 then
    try
      repeat
        if (Found.Attr and faDirectory) <> 0 then
          AddDirectory(Found.Name)
        else
          AddFile(Found.Name);
      until FindNext(Found) <> 0;
    finally
      FindClose(Found);
    end;
end;

procedure AddPathCompletions(var List: TLspCompletionList; const ProjectDir: string;
  const Cursor: TManifestCursor; Target: TManifestPathTarget; const Extensions: array of string);
var
  Completer: TPathCompleter;
  I: Integer;
begin
  if ProjectDir = '' then
    Exit;
  Completer := TPathCompleter.Create(ProjectDir, Cursor, Target);
  try
    for I := 0 to High(Extensions) do
      AppendString(Completer.FExtensions, Extensions[I]);
    Completer.FList := List;
    Completer.Run;
    List := Completer.FList;
  finally
    Completer.Free;
  end;
end;

end.
