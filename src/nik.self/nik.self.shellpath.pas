unit nik.self.shellpath;

{ The bin directory of nik in PATH, as text: the user PATH of Windows (entries separated by ';') and the block
  '# >>> nikrun >>>' in shell profiles. Changes neither the registry nor files; nik.self.platform does that. }

interface

const
  SelfProfileMarkerStart = '# >>> nikrun >>>';
  SelfProfileMarkerEnd   = '# <<< nikrun <<<';

{ True when TargetDir is a directory of the PATH of this process. }
function IsDirInCurrentPathEnv(const TargetDir: string): Boolean;

{ Appends DirToAdd to the list RawPath; False when it is there already (in any spelling). }
function AddEntryToWindowsPathList(const RawPath, DirToAdd: string; out UpdatedPath: string): Boolean;
{ Removes every spelling of DirToRemove; False, and RawPath unchanged, when there is none. }
function RemoveEntryFromWindowsPathList(const RawPath, DirToRemove: string; out UpdatedPath: string): Boolean;
{ A nikrun block in a profile goes from the start marker to the next marker, when that is an end marker. Only the
  markers and the export line of nik in it are ever removed or replaced: a marker without its counterpart is
  text like any other, and foreign lines in a block stay. All other lines keep their line breaks. }

{ Puts the nikrun block with PathExportExpr into a profile, in place of the older ones; False when nothing
  changes. }
function UpsertUnixProfilePathBlock(const ExistingContent, PathExportExpr: string; out UpdatedContent: string): Boolean;
{ Removes the nikrun blocks that export PathExportExpr; False, and the content unchanged, when there is none. }
function RemoveUnixProfilePathBlock(const ExistingContent: string; out UpdatedContent: string;
  const PathExportExpr: string): Boolean;

implementation

uses
  SysUtils, nik.types, nik.paths;

function IsDirInCurrentPathEnv(const TargetDir: string): Boolean;
var
  RawPath, Rest, Seg: string;
  P: Integer;
begin
  Result := False;
  RawPath := SysUtils.GetEnvironmentVariable('PATH');
  Rest := RawPath;
  while Rest <> '' do
  begin
    P := Pos(PathSeparator, Rest);
    if P = 0 then
    begin
      Seg := Trim(Rest);
      Rest := '';
    end
    else
    begin
      Seg := Trim(Copy(Rest, 1, P - 1));
      Delete(Rest, 1, P);
    end;
    if (Seg <> '') and SamePath(Seg, TargetDir) then
      Exit(True);
  end;
end;

function NormalizeWindowsPathSegment(const Entry: string): string;
begin
  Result := Trim(Entry);
  if (Length(Result) >= 2) and (Result[1] = '"') and (Result[Length(Result)] = '"') then
    Result := Trim(Copy(Result, 2, Length(Result) - 2));
  Result := NormalizeNativeSeparators(Result);
  while (Length(Result) > 3) and (Result[Length(Result)] = DirectorySeparator) do
    Delete(Result, Length(Result), 1);
end;

procedure SplitSemicolonEntries(const RawPath: string; out Entries: TStringArray);
var
  Rest, Part: string;
  P: Integer;
begin
  Entries := nil;
  Rest := RawPath;
  while Rest <> '' do
  begin
    P := Pos(';', Rest);
    if P = 0 then
    begin
      Part := Trim(Rest);
      Rest := '';
    end
    else
    begin
      Part := Trim(Copy(Rest, 1, P - 1));
      Delete(Rest, 1, P);
    end;
    if Part <> '' then
      AppendString(Entries, Part);
  end;
end;

function AddEntryToWindowsPathList(const RawPath, DirToAdd: string; out UpdatedPath: string): Boolean;
var
  Entries: TStringArray;
  NormTarget: string;
  I: Integer;
begin
  NormTarget := NormalizeWindowsPathSegment(DirToAdd);
  if NormTarget = '' then
  begin
    UpdatedPath := RawPath;
    Exit(False);
  end;

  SplitSemicolonEntries(RawPath, Entries);
  for I := 0 to High(Entries) do
    if SameText(NormalizeWindowsPathSegment(Entries[I]), NormTarget) then
    begin
      UpdatedPath := string.Join(';', Entries);
      Exit(False);
    end;

  AppendString(Entries, ExcludeTrailingPathDelimiter(Trim(DirToAdd)));
  UpdatedPath := string.Join(';', Entries);
  Result := True;
end;

function RemoveEntryFromWindowsPathList(const RawPath, DirToRemove: string; out UpdatedPath: string): Boolean;
var
  Entries, Kept: TStringArray;
  NormTarget: string;
  I: Integer;
begin
  Result := False;
  NormTarget := NormalizeWindowsPathSegment(DirToRemove);
  if (NormTarget = '') or (Trim(RawPath) = '') then
  begin
    UpdatedPath := RawPath;
    Exit(False);
  end;

  SplitSemicolonEntries(RawPath, Entries);
  Kept := nil;
  for I := 0 to High(Entries) do
  begin
    if SameText(NormalizeWindowsPathSegment(Entries[I]), NormTarget) then
      Result := True
    else
      AppendString(Kept, Entries[I]);
  end;

  if Result then
    UpdatedPath := string.Join(';', Kept)
  else
    UpdatedPath := RawPath;
end;

{ The lines of Content, each with its line break; the last one may have none. }
function SplitLines(const Content: string): TStringArray;
var
  Start, I: Integer;
begin
  Result := nil;
  Start := 1;
  for I := 1 to Length(Content) do
    if Content[I] = #10 then
    begin
      AppendString(Result, Copy(Content, Start, I - Start + 1));
      Start := I + 1;
    end;
  if Start <= Length(Content) then
    AppendString(Result, Copy(Content, Start, MaxInt));
end;

function ProfileExportLine(const PathExportExpr: string): string;
begin
  Result := 'export PATH="' + PathExportExpr + ':$PATH"';
end;

{ The end marker of the block that starts at Lines[StartIndex]; -1 when none starts there or it has no end. }
function FindBlockEnd(const Lines: TStringArray; StartIndex: Integer): Integer;
var
  I: Integer;
begin
  Result := -1;
  if Trim(Lines[StartIndex]) <> SelfProfileMarkerStart then
    Exit;
  for I := StartIndex + 1 to High(Lines) do
  begin
    if Trim(Lines[I]) = SelfProfileMarkerEnd then
      Exit(I);
    if Trim(Lines[I]) = SelfProfileMarkerStart then
      Exit;
  end;
end;

{ Whether nik wrote Line, an export of any directory: the line below its start marker. }
function IsAnyExportLine(const Line: string): Boolean;
begin
  Result := Trim(Line).StartsWith('export PATH="') and Trim(Line).EndsWith(':$PATH"');
end;

function UpsertUnixProfilePathBlock(const ExistingContent, PathExportExpr: string; out UpdatedContent: string): Boolean;
var
  Lines: TStringArray;
  ExportLine, Block: string;
  I, J, BlockEnd: Integer;
  Placed: Boolean;
begin
  ExportLine := ProfileExportLine(PathExportExpr);
  // LF also in a profile with CRLF: a shell would take the CR as a part of PATH
  Block := SelfProfileMarkerStart + #10 + ExportLine + #10 + SelfProfileMarkerEnd + #10;
  Lines := SplitLines(ExistingContent);
  UpdatedContent := '';
  Placed := False;

  I := 0;
  while I <= High(Lines) do
  begin
    BlockEnd := FindBlockEnd(Lines, I);
    if BlockEnd < 0 then
    begin
      UpdatedContent := UpdatedContent + Lines[I];
      Inc(I);
      Continue;
    end;
    if not Placed then
      UpdatedContent := UpdatedContent + Block;
    Placed := True;
    for J := I + 1 to BlockEnd - 1 do
      if (Trim(Lines[J]) <> ExportLine) and not ((J = I + 1) and IsAnyExportLine(Lines[J])) then
        UpdatedContent := UpdatedContent + Lines[J];
    I := BlockEnd + 1;
  end;

  if not Placed then
  begin
    if (UpdatedContent <> '') and (UpdatedContent[Length(UpdatedContent)] <> #10) then
      UpdatedContent := UpdatedContent + #10;
    // Always a blank line of its own, the one that RemoveUnixProfilePathBlock takes away
    if UpdatedContent <> '' then
      UpdatedContent := UpdatedContent + #10;
    UpdatedContent := UpdatedContent + Block;
  end;
  Result := UpdatedContent <> ExistingContent;
end;

function RemoveUnixProfilePathBlock(const ExistingContent: string; out UpdatedContent: string;
  const PathExportExpr: string): Boolean;
var
  Lines, Kept: TStringArray;
  ExportLine: string;
  I, J, BlockEnd, ExportCount: Integer;
begin
  Result := False;
  ExportLine := ProfileExportLine(PathExportExpr);
  Lines := SplitLines(ExistingContent);
  Kept := nil;

  I := 0;
  while I <= High(Lines) do
  begin
    BlockEnd := FindBlockEnd(Lines, I);
    ExportCount := 0;
    for J := I + 1 to BlockEnd - 1 do
      if Trim(Lines[J]) = ExportLine then
        Inc(ExportCount);
    if ExportCount = 0 then
    begin
      AppendString(Kept, Lines[I]);
      Inc(I);
      Continue;
    end;
    Result := True;
    if (Length(Kept) > 0) and (Kept[High(Kept)] = #10) then
      SetLength(Kept, Length(Kept) - 1);
    for J := I + 1 to BlockEnd - 1 do
      if Trim(Lines[J]) <> ExportLine then
        AppendString(Kept, Lines[J]);
    I := BlockEnd + 1;
  end;
  UpdatedContent := string.Join('', Kept);
end;

end.
