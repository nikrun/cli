unit nik.self.shellpath;

{ The bin directory of nik in PATH, as text: the user PATH of Windows (entries separated by ';') and the block
  '# >>> nikrun >>>' in shell profiles. Changes neither the registry nor files; nik.self.platform does that. }

interface

const
  SelfProfileMarkerStart = '# >>> nikrun >>>';
  SelfProfileMarkerEnd   = '# <<< nikrun <<<';

{ True when both paths name the same place: '..' and separators are resolved, a trailing separator does not
  count, case-insensitive on Windows. An empty path is the same as none. }
function SameFilePath(const LeftPath, RightPath: string): Boolean;
{ True when TargetDir is a directory of the PATH of this process. }
function IsDirInCurrentPathEnv(const TargetDir: string): Boolean;

{ Appends DirToAdd to the list RawPath; False when it is there already (in any spelling). }
function AddEntryToWindowsPathList(const RawPath, DirToAdd: string; out UpdatedPath: string): Boolean;
{ Removes every spelling of DirToRemove; False, and RawPath unchanged, when there is none. }
function RemoveEntryFromWindowsPathList(const RawPath, DirToRemove: string; out UpdatedPath: string): Boolean;
{ Puts the nikrun block with PathExportExpr into a profile, in place of an older one; False when nothing changes. }
function UpsertUnixProfilePathBlock(const ExistingContent, PathExportExpr: string; out UpdatedContent: string): Boolean;
{ Removes the nikrun blocks, with ExpectedPathExpr only those that export it; False when there is none. }
function RemoveUnixProfilePathBlock(const ExistingContent: string; out UpdatedContent: string;
  const ExpectedPathExpr: string = ''): Boolean;

implementation

uses
  SysUtils, nik.types, nik.paths;

function SameFilePath(const LeftPath, RightPath: string): Boolean;
var
  NormLeft, NormRight: string;
begin
  if (Trim(LeftPath) = '') or (Trim(RightPath) = '') then
    Exit(False);
  NormLeft := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(Trim(LeftPath))));
  NormRight := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(Trim(RightPath))));
  {$IFDEF WINDOWS}
  Result := SameText(NormLeft, NormRight);
  {$ELSE}
  Result := NormLeft = NormRight;
  {$ENDIF}
end;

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
    if (Seg <> '') and SameFilePath(Seg, TargetDir) then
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

function WithLfLineBreaks(const Text: string): string;
begin
  Result := StringReplace(StringReplace(Text, #13#10, #10, [rfReplaceAll]), #13, #10, [rfReplaceAll]);
end;

procedure SplitLines(const Content: string; out Lines: TStringArray);
var
  Normalized: string;
  StartIdx, I: Integer;
begin
  Lines := nil;
  Normalized := WithLfLineBreaks(Content);
  StartIdx := 1;
  for I := 1 to Length(Normalized) do
  begin
    if Normalized[I] = #10 then
    begin
      AppendString(Lines, Copy(Normalized, StartIdx, I - StartIdx));
      StartIdx := I + 1;
    end;
  end;
  if StartIdx <= Length(Normalized) then
    AppendString(Lines, Copy(Normalized, StartIdx, MaxInt));
end;

function UpsertUnixProfilePathBlock(const ExistingContent, PathExportExpr: string; out UpdatedContent: string): Boolean;
var
  Lines, OutLines: TStringArray;
  InBlock, Replaced: Boolean;
  ExportLine: string;
  I: Integer;
begin
  ExportLine := 'export PATH="' + PathExportExpr + ':$PATH"';
  SplitLines(ExistingContent, Lines);
  OutLines := nil;
  InBlock := False;
  Replaced := False;

  for I := 0 to High(Lines) do
  begin
    if Trim(Lines[I]) = SelfProfileMarkerStart then
    begin
      InBlock := True;
      if not Replaced then
      begin
        AppendString(OutLines, SelfProfileMarkerStart);
        AppendString(OutLines, ExportLine);
        AppendString(OutLines, SelfProfileMarkerEnd);
        Replaced := True;
      end;
      Continue;
    end;
    if InBlock then
    begin
      if Trim(Lines[I]) = SelfProfileMarkerEnd then
        InBlock := False;
      Continue;
    end;
    AppendString(OutLines, Lines[I]);
  end;

  if not Replaced then
  begin
    if (Length(OutLines) > 0) and (Trim(OutLines[High(OutLines)]) <> '') then
      AppendString(OutLines, '');
    AppendString(OutLines, SelfProfileMarkerStart);
    AppendString(OutLines, ExportLine);
    AppendString(OutLines, SelfProfileMarkerEnd);
  end;

  UpdatedContent := string.Join(#10, OutLines) + #10;
  Result := UpdatedContent <> WithLfLineBreaks(ExistingContent);
end;

function RemoveUnixProfilePathBlock(const ExistingContent: string; out UpdatedContent: string;
  const ExpectedPathExpr: string): Boolean;
var
  Lines, OutLines, BlockLines: TStringArray;
  InBlock, RemovedAny, BlockMatches: Boolean;
  ExpectedSnippet: string;
  I, J: Integer;
begin
  SplitLines(ExistingContent, Lines);
  OutLines := nil;
  BlockLines := nil;
  InBlock := False;
  RemovedAny := False;
  if ExpectedPathExpr <> '' then
    ExpectedSnippet := '"' + ExpectedPathExpr + ':$PATH"'
  else
    ExpectedSnippet := '';

  for I := 0 to High(Lines) do
  begin
    if Trim(Lines[I]) = SelfProfileMarkerStart then
    begin
      InBlock := True;
      BlockLines := nil;
      AppendString(BlockLines, Lines[I]);
      Continue;
    end;
    if InBlock then
    begin
      AppendString(BlockLines, Lines[I]);
      if Trim(Lines[I]) = SelfProfileMarkerEnd then
      begin
        InBlock := False;
        BlockMatches := ExpectedSnippet = '';
        if not BlockMatches then
          for J := 0 to High(BlockLines) do
            if Pos(ExpectedSnippet, BlockLines[J]) > 0 then
            begin
              BlockMatches := True;
              Break;
            end;

        if BlockMatches then
        begin
          RemovedAny := True;
          if (Length(OutLines) > 0) and (OutLines[High(OutLines)] = '') then
            SetLength(OutLines, Length(OutLines) - 1);
        end
        else
          for J := 0 to High(BlockLines) do
            AppendString(OutLines, BlockLines[J]);
        BlockLines := nil;
      end;
      Continue;
    end;
    AppendString(OutLines, Lines[I]);
  end;

  if InBlock then
    for J := 0 to High(BlockLines) do
      AppendString(OutLines, BlockLines[J]);

  if not RemovedAny then
  begin
    UpdatedContent := ExistingContent;
    Exit(False);
  end;

  UpdatedContent := string.Join(#10, OutLines);
  if Length(OutLines) > 0 then
    UpdatedContent := UpdatedContent + #10;
  Result := True;
end;

end.
