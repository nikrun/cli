unit nik.lsp.overlay;

{ The open documents as files: the compiler reads the unsaved text of the editor from a copy in the cache, laid
  out like the project. }

interface

uses
  SysUtils, nik.protocol.rpc.lsp.documents;

type
  TNikOverlayFileEntry = record
    RelSlashSuffix: string; // Lowercase '/overlay/<relpath>' with forward slashes
    OverlayPath: string;
    OrigPath: string;
    ClientUri: string;
    { The buffer as written into the overlay: the text the compiler reads, while the open document may
      change meanwhile. }
    Text: string;
  end;
  TNikOverlayFileEntryArray = array of TNikOverlayFileEntry;

  { The overlay copies of the open documents; Default(TNikOverlay) has none. }
  TNikOverlay = record
    Files: TNikOverlayFileEntryArray;
    { Writes the open Pascal documents of DocStore (nil: none) below OverlayDir, those of the project at their
      path relative to ProjectDir, and deletes what lies there of documents no longer open. Unchanged copies are
      not written again. Without OverlayDir there are no copies. }
    procedure Sync(const OverlayDir, ProjectDir: string; DocStore: TLspDocumentStore);
    { The overlay copy of OrigPath when it is open in the editor, else OrigPath when it exists, else ''. }
    function CopyOrFile(const OrigPath: string): string;
    { Dirs in order, each preceded by the overlay directories of the open documents that come from it. }
    function WithOverlayDirs(const Dirs: TStringArray): TStringArray;
    { The file whose copy the compiler names with Path, also when it writes the path in another way; -1 when
      Path is no copy. }
    function IndexOfCopy(const Path: string): Integer;
    { The only file with the name FileName (without directory), -1 when there is none or more than one. }
    function IndexOfFileName(const FileName: string): Integer;
    { The file of the document ClientUri, -1 when it has no copy. }
    function IndexOfUri(const ClientUri: string): Integer;
  end;

implementation

uses
  Classes, nik.types, nik.paths, nik.fs;

function SameFilePathNative(const A, B: string): Boolean;
begin
  {$IFDEF WINDOWS}
  Result := SameText(NormalizeNativeSeparators(A), NormalizeNativeSeparators(B));
  {$ELSE}
  Result := NormalizeNativeSeparators(A) = NormalizeNativeSeparators(B);
  {$ENDIF}
end;

function ToForwardSlashLower(const APath: string): string;
var
  I: Integer;
begin
  Result := LowerCase(APath);
  for I := 1 to Length(Result) do
    if Result[I] = '\' then
      Result[I] := '/';
end;

function Fnv1aHex32(const AText: string): string;
var
  H: Cardinal;
  I: Integer;
  S: string;
begin
  {$IFDEF WINDOWS}
  S := LowerCase(NormalizeNativeSeparators(AText));
  {$ELSE}
  S := NormalizeNativeSeparators(AText);
  {$ENDIF}
  H := Cardinal($811C9DC5);
  for I := 1 to Length(S) do
  begin
    H := H xor Byte(S[I]);
    H := Cardinal(QWord(H) * QWord($01000193));
  end;
  Result := IntToHex(H, 8);
end;

function DiskFileHasUtf8Bom(const AFilePath: string): Boolean;
var
  FS: TFileStream;
  Bom: array[0..2] of Byte;
begin
  Result := False;
  if (AFilePath = '') or (not FileExists(AFilePath)) then
    Exit;
  try
    FS := TFileStream.Create(AFilePath, fmOpenRead or fmShareDenyNone);
    try
      if FS.Size < 3 then
        Exit(False);
      FS.ReadBuffer(Bom[0], 3);
      Result := (Bom[0] = $EF) and (Bom[1] = $BB) and (Bom[2] = $BF);
    finally
      FS.Free;
    end;
  except
    Result := False;
  end;
end;

function FileContentEquals(const AFilePath, AExpectedText: string): Boolean;
var
  FS: TFileStream;
  DiskBytes: RawByteString;
begin
  Result := False;
  if not FileExists(AFilePath) then
    Exit;
  try
    FS := TFileStream.Create(AFilePath, fmOpenRead or fmShareDenyNone);
    try
      if FS.Size <> Length(AExpectedText) then
        Exit(False);
      if FS.Size = 0 then
        Exit(True);
      DiskBytes := '';
      SetLength(DiskBytes, FS.Size);
      FS.ReadBuffer(DiskBytes[1], FS.Size);
      Result := CompareByte(DiskBytes[1], AExpectedText[1], Length(AExpectedText)) = 0;
    finally
      FS.Free;
    end;
  except
    Result := False;
  end;
end;

procedure WriteOverlayFileUtf8(const AFilePath, AText: string);
var
  FS: TFileStream;
begin
  EnsureDirExists(ExtractFileDir(AFilePath));
  FS := TFileStream.Create(AFilePath, fmCreate);
  try
    if Length(AText) > 0 then
      FS.WriteBuffer(AText[1], Length(AText));
  finally
    FS.Free;
  end;
end;

{ Deletes the files below ADir that are no overlay of AActiveEntries. }
procedure PruneOverlayDirRecursive(const ADir: string; const AActiveEntries: TNikOverlayFileEntryArray);
var
  SR: TSearchRec;
  CleanDir, FullItem: string;
  I: Integer;
  KeepFile: Boolean;
begin
  if (ADir = '') or (not DirectoryExists(ADir)) then
    Exit;

  CleanDir := IncludeTrailingPathDelimiter(ADir);
  if FindFirst(CleanDir + AllFilesMask, faAnyFile, SR) = 0 then
  begin
    try
      repeat
        if (SR.Name = '.') or (SR.Name = '..') then
          Continue;
        FullItem := CleanDir + SR.Name;
        if (SR.Attr and faDirectory) <> 0 then
        begin
          PruneOverlayDirRecursive(FullItem, AActiveEntries);
          {$I-}
          RemoveDir(FullItem);
          {$I+}
          if IOResult <> 0 then
            ; // Non-empty directory stays
        end
        else
        begin
          KeepFile := False;
          for I := 0 to High(AActiveEntries) do
            if SameFilePathNative(FullItem, AActiveEntries[I].OverlayPath) then
            begin
              KeepFile := True;
              Break;
            end;
          if not KeepFile then
            SysUtils.DeleteFile(FullItem);
        end;
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
  end;
end;

{ The path of the copy of OrigPath below the overlay directory. A file outside the project (ProjectPrefix: its
  directory with the delimiter) goes into a directory named after its own. }
function OverlaySubpath(const OrigPath, ProjectPrefix: string): string;
var
  InsideProject: Boolean;
begin
  {$IFDEF WINDOWS}
  InsideProject := (Length(OrigPath) > Length(ProjectPrefix)) and
                   SameText(Copy(OrigPath, 1, Length(ProjectPrefix)), ProjectPrefix);
  {$ELSE}
  InsideProject := (Length(OrigPath) > Length(ProjectPrefix)) and
                   (Copy(OrigPath, 1, Length(ProjectPrefix)) = ProjectPrefix);
  {$ENDIF}
  if InsideProject then
    Result := Copy(OrigPath, Length(ProjectPrefix) + 1, MaxInt)
  else
    Result := JoinPath(JoinPath('_ext', Fnv1aHex32(ExtractFileDir(OrigPath))), ExtractFileName(OrigPath));
end;

{ The bytes the compiler reads for the document text Text of the file OrigPath.
  Preserve original disk UTF-8 BOM on overlay files (VS Code strips BOM in didOpen/didChange,
  which otherwise triggers FPC error 2089 when an open unit includes a BOM-prefixed .inc file on disk). }
function OverlayBytes(const Text, OrigPath: string): string;
var
  HasLeadingBom: Boolean;
begin
  HasLeadingBom := (Length(Text) >= 3) and (Text[1] = #$EF) and (Text[2] = #$BB) and (Text[3] = #$BF);
  if (not HasLeadingBom) and DiskFileHasUtf8Bom(OrigPath) then
    Result := #$EF#$BB#$BF + Text
  else
    Result := Text;
end;

{ TNikOverlay }

procedure TNikOverlay.Sync(const OverlayDir, ProjectDir: string; DocStore: TLspDocumentStore);
var
  ProjectPrefix, OrigPath, Subpath, CopyPath, Bytes: string;
  I, Count: Integer;
  Doc: TLspDocument;
begin
  Files := nil;
  if OverlayDir = '' then
    Exit;

  if (DocStore <> nil) and (DocStore.Count > 0) then
  begin
    ProjectPrefix := IncludeTrailingPathDelimiter(ExpandFileName(ProjectDir));
    Count := 0;
    SetLength(Files, DocStore.Count);
    for I := 0 to DocStore.Count - 1 do
    begin
      Doc := DocStore[I];
      if (Doc = nil) or (Trim(Doc.FilePath) = '') or (not IsPascalSourceOrIncludeFile(Doc.FilePath)) then
        Continue;

      OrigPath := ExpandFileName(NormalizeNativeSeparators(Doc.FilePath));
      Subpath := OverlaySubpath(OrigPath, ProjectPrefix);
      CopyPath := JoinPath(OverlayDir, Subpath);
      Bytes := OverlayBytes(Doc.Text, OrigPath);
      if not FileContentEquals(CopyPath, Bytes) then
        try
          WriteOverlayFileUtf8(CopyPath, Bytes);
        except
          Continue;
        end;

      Files[Count].RelSlashSuffix := '/overlay/' + ToForwardSlashLower(Subpath);
      Files[Count].OverlayPath := CopyPath;
      Files[Count].OrigPath := OrigPath;
      Files[Count].ClientUri := Doc.Uri;
      Files[Count].Text := Doc.Text;
      Inc(Count);
    end;
    SetLength(Files, Count);
  end;

  if DirectoryExists(OverlayDir) then
    PruneOverlayDirRecursive(OverlayDir, Files);
end;

function TNikOverlay.CopyOrFile(const OrigPath: string): string;
var
  I: Integer;
begin
  for I := 0 to High(Files) do
    if SameFilePathNative(OrigPath, Files[I].OrigPath) then
      Exit(Files[I].OverlayPath);
  if FileExists(OrigPath) then
    Result := OrigPath
  else
    Result := '';
end;

function TNikOverlay.WithOverlayDirs(const Dirs: TStringArray): TStringArray;
var
  I, J: Integer;
begin
  Result := nil;
  for I := 0 to High(Dirs) do
  begin
    for J := 0 to High(Files) do
      if SameFilePathNative(ExtractFileDir(Files[J].OrigPath), Dirs[I]) then
        AppendUniqueDir(Result, ExtractFileDir(Files[J].OverlayPath));
    AppendUniqueDir(Result, Dirs[I]);
  end;
end;

function TNikOverlay.IndexOfCopy(const Path: string): Integer;
var
  I: Integer;
  SlashLower, Suffix: string;
begin
  SlashLower := ToForwardSlashLower(Path);
  for I := 0 to High(Files) do
  begin
    if SameFilePathNative(Path, Files[I].OverlayPath) then
      Exit(I);
    Suffix := Files[I].RelSlashSuffix;
    if (Suffix <> '') and (Length(SlashLower) >= Length(Suffix)) and
       (Copy(SlashLower, Length(SlashLower) - Length(Suffix) + 1, Length(Suffix)) = Suffix) then
      Exit(I);
  end;
  Result := -1;
end;

function TNikOverlay.IndexOfFileName(const FileName: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to High(Files) do
    if SameText(FileName, ExtractFileName(Files[I].OrigPath)) then
    begin
      if Result >= 0 then
        Exit(-1);
      Result := I;
    end;
end;

function TNikOverlay.IndexOfUri(const ClientUri: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(Files) do
    if Files[I].ClientUri = ClientUri then
      Exit(I);
  Result := -1;
end;

end.
