unit nik.paths.patterns;

{ Glob patterns in the search-path lists of nik.yaml ('src/**', 'vendor/*'). nik expands them into the
  directories they name before anything else sees the list, so the compiler, the language server, the test
  discovery and the debugger all get the same plain, sorted directories and Free Pascal never sees a '*'.

  '*' matches any run of characters inside one path segment, '**' (only as a whole segment) zero or more
  directory levels. A wildcard never reaches a directory whose name starts with '.', 'node_modules', a
  directory with its own nik.yaml (another package) or a symbolic link. Exclusions ('excludePaths') use the
  same syntax and remove a matched directory together with everything below it. }

interface

uses
  SysUtils;

type
  TSearchPathExpansion = record
    { The entries with every pattern replaced by its directories, in manifest order; a pattern's directories
      come parent first, siblings sorted. Paths use '/' and stay relative when the entry was relative. }
    Paths: TStringArray;
    { Parallel to Paths: True for a directory a pattern produced. }
    FromPattern: array of Boolean;
    { Parallel to the entries: the directories each one contributed after the exclusions (1 for a literal
      entry, 0 for '' and for a literal that was already listed). }
    Counts: array of Integer;
    { Parallel to the entries: the directories a pattern matched before the exclusions. }
    Matches: array of Integer;
    { Parallel to the exclusions: the directories each one removed, a removed subtree counted once. }
    Excluded: array of Integer;
    { Literal entries an exclusion covers; they are kept, because a literal entry is explicit. }
    CoveredLiterals: TStringArray;
    { Appends Path unless it is listed already (compared as paths). }
    procedure AddPath(const Path: string; IsFromPattern: Boolean);
    procedure AddCoveredLiteral(const Entry: string);
  end;

{ True for an entry that contains a wildcard. }
function IsSearchPathPattern(const Entry: string): Boolean;

{ The reason Entry is not a valid search-path entry, '' when it is: question marks, brackets and braces are
  reserved for later pattern syntax, a leading '!' is not an exclusion (excludePaths is), and '**' must be a
  whole segment. }
function SearchPathEntryError(const Entry: string): string;

{ Expands Entries relative to BaseDir and applies Excludes to the directories the patterns produce. Literal
  entries are kept as written, also when they do not exist. '' and '$reset' entries are skipped. }
function ExpandSearchPaths(const BaseDir: string; const Entries, Excludes: TStringArray): TSearchPathExpansion;

{ The directories Pattern matches below BaseDir without exclusions, as ExpandSearchPaths lists them. }
function MatchSearchPathPattern(const BaseDir, Pattern: string): TStringArray;

{ True for the file name of a unit: .pas, .pp or .p. }
function IsUnitFileName(const Name: string): Boolean;

{ Looks for a unit (.pas, .pp, .p) that exists in two of Dirs (absolute) where at least one of the two
  directories came from a pattern (FromPattern parallel to Dirs): Free Pascal would silently take the first.
  Returns '' or an error message naming FieldName and both files, shown relative to BaseDir. }
function FindDuplicatePatternUnit(const BaseDir, FieldName: string; const Dirs: TStringArray;
  const FromPattern: array of Boolean): string;

implementation

uses
  Classes, nik.paths;

type
  { An entry split at its first wildcard: Prefix is the literal start ('src', '/' for a rooted entry, '' for
    none), Rest the segments from the first wildcard on, without empty ones. }
  TParsedPattern = record
    Prefix: string;
    Rest: TStringArray;
    class function Parse(const Entry: string): TParsedPattern; static;
    { The directory the walk starts in: Prefix resolved against BaseDir. }
    function StartDir(const BaseDir: string): string;
    { True when the segments Path[0..Count-1] match Rest. }
    function Covers(const Path: TStringArray; Count: Integer): Boolean;
    { True when Rest[Idx..] holds nothing but '**', so a directory already matches as it is. }
    function OnlyGlobstarsFrom(Idx: Integer): Boolean;
  end;

  TPreparedExclude = record
    { The start directory of the exclusion, '' for an empty entry (which excludes nothing). }
    PrefixAbs: string;
    Pattern: TParsedPattern;
  end;

  { The exclusions of a list, resolved against the project directory once. }
  TExcludeSet = record
    Items: array of TPreparedExclude;
    class function Prepare(const BaseDir: string; const Excludes: TStringArray): TExcludeSet; static;
    { The index of the first exclusion that covers Dir or one of its parents, -1 when none does. }
    function IndexCovering(const Dir: string): Integer;
  end;

  { Walks the directories of one pattern after another; the exclusions and their counts span all of them. }
  TPatternWalker = record
  private
    FFoundAbs: TStringArray;
    procedure Add(const AbsDir, OutPath: string);
    procedure Walk(const AbsDir, OutPath: string; const Pattern: TParsedPattern; Idx: Integer);
  public
    Excludes: TExcludeSet;
    { Parallel to Excludes.Items: the directories each one removed. }
    ExcludedCounts: array of Integer;
    { Of the last Run: the directories found, as they are listed. }
    Found: TStringArray;
    { Of the last Run: the directories the pattern matched before the exclusions. }
    Matched: Integer;
    class function Create(const BaseDir: string; const ExcludeEntries: TStringArray): TPatternWalker; static;
    { The directories Pattern names below BaseDir, without those the exclusions remove ('.' for BaseDir). }
    function Run(const BaseDir, Pattern: string): TStringArray;
  end;

function IsSearchPathPattern(const Entry: string): Boolean;
begin
  Result := Pos('*', Entry) > 0;
end;

function SplitSegments(const Path: string): TStringArray;
var
  I, Start, N: Integer;
  Norm: string;
begin
  Result := nil;
  Norm := NormalizeForwardSlashes(Path);
  Start := 1;
  for I := 1 to Length(Norm) + 1 do
    if (I > Length(Norm)) or (Norm[I] = '/') then
    begin
      N := Length(Result);
      SetLength(Result, N + 1);
      Result[N] := Copy(Norm, Start, I - Start);
      Start := I + 1;
    end;
end;

function SearchPathEntryError(const Entry: string): string;
var
  Trimmed, Seg: string;
  Segs: TStringArray;
  I: Integer;
begin
  Result := '';
  Trimmed := Trim(Entry);
  if Trimmed = '' then
    Exit;
  if Trimmed[1] = '!' then
    Exit(Format('Search path `%s` starts with `!`: list directories to leave out in `excludePaths` instead.',
      [Trimmed]));
  for I := 1 to Length(Trimmed) do
    if Trimmed[I] in ['?', '[', ']', '{', '}'] then
      Exit(Format('Search path `%s` contains `%s`: only `*` and `**` are supported as wildcards.',
        [Trimmed, Trimmed[I]]));
  Segs := SplitSegments(Trimmed);
  for I := 0 to High(Segs) do
  begin
    Seg := Segs[I];
    if (Pos('**', Seg) > 0) and (Seg <> '**') then
      Exit(Format('Search path `%s` contains `%s`: `**` must be a whole path segment, as in `src/**`.',
        [Trimmed, Seg]));
  end;
end;

{ '*' in Pattern matches any run of characters of Name; case-insensitive on Windows. }
function SegmentMatches(const Pattern, Name: string): Boolean;
var
  P, N, StarP, StarN: Integer;
  PC, NC: string;
begin
  {$IFDEF WINDOWS}
  PC := LowerCase(Pattern);
  NC := LowerCase(Name);
  {$ELSE}
  PC := Pattern;
  NC := Name;
  {$ENDIF}
  P := 1;
  N := 1;
  StarP := 0;
  StarN := 0;
  while N <= Length(NC) do
  begin
    if (P <= Length(PC)) and (PC[P] = '*') then
    begin
      StarP := P;
      StarN := N;
      Inc(P);
    end
    else if (P <= Length(PC)) and (PC[P] = NC[N]) then
    begin
      Inc(P);
      Inc(N);
    end
    else if StarP > 0 then
    begin
      P := StarP + 1;
      Inc(StarN);
      N := StarN;
    end
    else
      Exit(False);
  end;
  while (P <= Length(PC)) and (PC[P] = '*') do
    Inc(P);
  Result := P > Length(PC);
end;

{ True when the segments Path[0..Count-1] match the pattern segments Pat[PatIdx..] ('**' = zero or more). }
function SegmentsMatch(const Pat: TStringArray; PatIdx: Integer; const Path: TStringArray;
  PathIdx, Count: Integer): Boolean;
begin
  if PatIdx > High(Pat) then
    Exit(PathIdx = Count);
  if Pat[PatIdx] = '**' then
  begin
    if SegmentsMatch(Pat, PatIdx + 1, Path, PathIdx, Count) then
      Exit(True);
    Result := (PathIdx < Count) and SegmentsMatch(Pat, PatIdx, Path, PathIdx + 1, Count);
    Exit;
  end;
  Result := (PathIdx < Count) and SegmentMatches(Pat[PatIdx], Path[PathIdx]) and
    SegmentsMatch(Pat, PatIdx + 1, Path, PathIdx + 1, Count);
end;

{ TParsedPattern }

class function TParsedPattern.Parse(const Entry: string): TParsedPattern;
var
  Segs: TStringArray;
  I, First, J: Integer;
begin
  Result := Default(TParsedPattern);
  Segs := SplitSegments(Trim(Entry));
  First := Length(Segs);
  for I := 0 to High(Segs) do
    if Pos('*', Segs[I]) > 0 then
    begin
      First := I;
      Break;
    end;
  for I := 0 to First - 1 do
    if I = 0 then
      Result.Prefix := Segs[0]
    else
      Result.Prefix := Result.Prefix + '/' + Segs[I];
  // A rooted entry ('/opt/**') keeps its leading separator
  if (First > 0) and (Result.Prefix = '') then
    Result.Prefix := '/';
  // Empty segments from doubled or trailing separators carry no meaning
  for J := First to High(Segs) do
    if Segs[J] <> '' then
    begin
      I := Length(Result.Rest);
      SetLength(Result.Rest, I + 1);
      Result.Rest[I] := Segs[J];
    end;
end;

function TParsedPattern.StartDir(const BaseDir: string): string;
begin
  if Prefix = '' then
    Result := ExcludeTrailingPathDelimiter(ExpandFileName(BaseDir))
  else
    Result := ExcludeTrailingPathDelimiter(ResolveRelativePath(BaseDir, Prefix));
end;

function TParsedPattern.Covers(const Path: TStringArray; Count: Integer): Boolean;
begin
  Result := SegmentsMatch(Rest, 0, Path, 0, Count);
end;

function TParsedPattern.OnlyGlobstarsFrom(Idx: Integer): Boolean;
var
  I: Integer;
begin
  for I := Idx to High(Rest) do
    if Rest[I] <> '**' then
      Exit(False);
  Result := True;
end;

{ The segments of Dir below Base ('' for Base itself); False when Dir is not inside Base. }
function RelativeSegments(const Dir, Base: string; out Segs: TStringArray): Boolean;
var
  Rel: string;
begin
  Segs := nil;
  if not IsPathInside(Dir, Base) then
    Exit(False);
  Result := True;
  Rel := Copy(ExcludeTrailingPathDelimiter(Dir), Length(IncludeTrailingPathDelimiter(Base)) + 1, MaxInt);
  if Rel <> '' then
    Segs := SplitSegments(Rel);
end;

{ TExcludeSet }

class function TExcludeSet.Prepare(const BaseDir: string; const Excludes: TStringArray): TExcludeSet;
var
  I: Integer;
begin
  Result := Default(TExcludeSet);
  SetLength(Result.Items, Length(Excludes));
  for I := 0 to High(Excludes) do
  begin
    Result.Items[I].Pattern := TParsedPattern.Parse(Excludes[I]);
    if Trim(Excludes[I]) = '' then
      Result.Items[I].PrefixAbs := ''
    else
      Result.Items[I].PrefixAbs := Result.Items[I].Pattern.StartDir(BaseDir);
  end;
end;

function TExcludeSet.IndexCovering(const Dir: string): Integer;
var
  I, K: Integer;
  Segs: TStringArray;
begin
  for I := 0 to High(Items) do
  begin
    if Items[I].PrefixAbs = '' then
      Continue;
    if not RelativeSegments(Dir, Items[I].PrefixAbs, Segs) then
      Continue;
    // A covered parent covers its whole subtree
    for K := 0 to Length(Segs) do
      if Items[I].Pattern.Covers(Segs, K) then
        Exit(I);
  end;
  Result := -1;
end;

function JoinOut(const Rel, Name: string): string;
begin
  if Rel = '' then
    Result := Name
  else if Rel[Length(Rel)] = '/' then
    Result := Rel + Name
  else
    Result := Rel + '/' + Name;
end;

{$PUSH}
{$WARN SYMBOL_PLATFORM OFF}
{ A directory a wildcard may enter: no link, no hidden folder, no node_modules, no other package. }
function IsWalkableChild(const Dir: string; const Rec: TSearchRec): Boolean;
begin
  Result := ((Rec.Attr and faDirectory) <> 0) and ((Rec.Attr and faSymLink) = 0) and
    (Rec.Name <> '') and (Rec.Name[1] <> '.') and (not SameText(Rec.Name, 'node_modules')) and
    (ManifestInDir(IncludeTrailingPathDelimiter(Dir) + Rec.Name) = '');
end;

{ The directories below Dir a wildcard may enter, sorted by their lower-case names. }
function WalkableChildren(const Dir: string): TStringArray;
var
  Rec: TSearchRec;
  I, J, N: Integer;
  Name: string;
begin
  Result := nil;
  if FindFirst(IncludeTrailingPathDelimiter(Dir) + AllFilesMask, faAnyFile or faSymLink, Rec) = 0 then
    try
      repeat
        if (Rec.Name = '.') or (Rec.Name = '..') or not IsWalkableChild(Dir, Rec) then
          Continue;
        N := Length(Result);
        SetLength(Result, N + 1);
        Result[N] := Rec.Name;
      until FindNext(Rec) <> 0;
    finally
      FindClose(Rec);
    end;
  for I := 1 to High(Result) do
  begin
    Name := Result[I];
    J := I - 1;
    while (J >= 0) and ((CompareStr(LowerCase(Result[J]), LowerCase(Name)) > 0) or
      ((LowerCase(Result[J]) = LowerCase(Name)) and (CompareStr(Result[J], Name) > 0))) do
    begin
      Result[J + 1] := Result[J];
      Dec(J);
    end;
    Result[J + 1] := Name;
  end;
end;
{$POP}

{ TPatternWalker }

class function TPatternWalker.Create(const BaseDir: string; const ExcludeEntries: TStringArray): TPatternWalker;
begin
  Result := Default(TPatternWalker);
  Result.Excludes := TExcludeSet.Prepare(BaseDir, ExcludeEntries);
  SetLength(Result.ExcludedCounts, Length(ExcludeEntries));
end;

procedure TPatternWalker.Add(const AbsDir, OutPath: string);
var
  I, N: Integer;
begin
  for I := 0 to High(FFoundAbs) do
    if SamePathText(FFoundAbs[I], AbsDir) then
      Exit;
  N := Length(Found);
  SetLength(Found, N + 1);
  SetLength(FFoundAbs, N + 1);
  Found[N] := OutPath;
  FFoundAbs[N] := AbsDir;
end;

procedure TPatternWalker.Walk(const AbsDir, OutPath: string; const Pattern: TParsedPattern; Idx: Integer);
var
  Children: TStringArray;
  I, Ex: Integer;
  Seg: string;
begin
  if not DirectoryExists(AbsDir) then
    Exit;
  Ex := Excludes.IndexCovering(AbsDir);
  if Ex >= 0 then
  begin
    Inc(ExcludedCounts[Ex]);
    // A directory the rest of the pattern matches as it is still counts: the pattern is not empty
    if Pattern.OnlyGlobstarsFrom(Idx) then
      Inc(Matched);
    Exit;
  end;
  if Idx > High(Pattern.Rest) then
  begin
    Inc(Matched);
    Add(AbsDir, OutPath);
    Exit;
  end;
  Seg := Pattern.Rest[Idx];
  if Seg = '**' then
  begin
    Walk(AbsDir, OutPath, Pattern, Idx + 1);
    Children := WalkableChildren(AbsDir);
    for I := 0 to High(Children) do
      Walk(IncludeTrailingPathDelimiter(AbsDir) + Children[I], JoinOut(OutPath, Children[I]), Pattern, Idx);
  end
  else if Pos('*', Seg) > 0 then
  begin
    Children := WalkableChildren(AbsDir);
    for I := 0 to High(Children) do
      if SegmentMatches(Seg, Children[I]) then
        Walk(IncludeTrailingPathDelimiter(AbsDir) + Children[I], JoinOut(OutPath, Children[I]), Pattern,
          Idx + 1);
  end
  else
    Walk(IncludeTrailingPathDelimiter(AbsDir) + Seg, JoinOut(OutPath, Seg), Pattern, Idx + 1);
end;

function TPatternWalker.Run(const BaseDir, Pattern: string): TStringArray;
var
  Parsed: TParsedPattern;
  I: Integer;
begin
  Parsed := TParsedPattern.Parse(Pattern);
  Found := nil;
  FFoundAbs := nil;
  Matched := 0;
  Walk(Parsed.StartDir(BaseDir), Parsed.Prefix, Parsed, 0);
  Result := Found;
  for I := 0 to High(Result) do
    if Result[I] = '' then
      Result[I] := '.';
end;

{ TSearchPathExpansion }

procedure TSearchPathExpansion.AddPath(const Path: string; IsFromPattern: Boolean);
var
  K: Integer;
begin
  for K := 0 to High(Paths) do
    if SamePathText(ExcludeTrailingPathDelimiter(NormalizeForwardSlashes(Paths[K])),
      ExcludeTrailingPathDelimiter(NormalizeForwardSlashes(Path))) then
      Exit;
  K := Length(Paths);
  SetLength(Paths, K + 1);
  SetLength(FromPattern, K + 1);
  Paths[K] := Path;
  FromPattern[K] := IsFromPattern;
end;

procedure TSearchPathExpansion.AddCoveredLiteral(const Entry: string);
var
  N: Integer;
begin
  N := Length(CoveredLiterals);
  SetLength(CoveredLiterals, N + 1);
  CoveredLiterals[N] := Entry;
end;

function MatchSearchPathPattern(const BaseDir, Pattern: string): TStringArray;
var
  Walker: TPatternWalker;
begin
  Walker := TPatternWalker.Create(BaseDir, nil);
  Result := Walker.Run(BaseDir, Pattern);
end;

function ExpandSearchPaths(const BaseDir: string; const Entries, Excludes: TStringArray): TSearchPathExpansion;
var
  Walker: TPatternWalker;
  I, J, Before: Integer;
  Entry: string;
  Dirs: TStringArray;
begin
  Result := Default(TSearchPathExpansion);
  SetLength(Result.Counts, Length(Entries));
  SetLength(Result.Matches, Length(Entries));
  Walker := TPatternWalker.Create(BaseDir, Excludes);
  for I := 0 to High(Entries) do
  begin
    Entry := Trim(Entries[I]);
    if (Entry = '') or SameText(Entry, '$reset') then
      Continue;
    Before := Length(Result.Paths);
    if IsSearchPathPattern(Entry) then
    begin
      Dirs := Walker.Run(BaseDir, Entry);
      Result.Matches[I] := Walker.Matched;
      for J := 0 to High(Dirs) do
        Result.AddPath(Dirs[J], True);
    end
    else
    begin
      Result.Matches[I] := 1;
      Result.AddPath(Entry, False);
      if Walker.Excludes.IndexCovering(ResolveRelativePath(BaseDir, Entry)) >= 0 then
        Result.AddCoveredLiteral(Entry);
    end;
    Result.Counts[I] := Length(Result.Paths) - Before;
  end;
  Result.Excluded := Walker.ExcludedCounts;
end;

function IsUnitFileName(const Name: string): Boolean;
var
  Ext: string;
begin
  Ext := LowerCase(ExtractFileExt(Name));
  Result := (Ext = '.pas') or (Ext = '.pp') or (Ext = '.p');
end;

function DisplayPath(const BaseDir, Path: string): string;
var
  Base: string;
begin
  Base := IncludeTrailingPathDelimiter(ExpandFileName(BaseDir));
  if SamePathText(Copy(Path, 1, Length(Base)), Base) then
    Result := NormalizeForwardSlashes(Copy(Path, Length(Base) + 1, MaxInt))
  else
    Result := Path;
end;

{$PUSH}
{$WARN SYMBOL_PLATFORM OFF}
function FindDuplicatePatternUnit(const BaseDir, FieldName: string; const Dirs: TStringArray;
  const FromPattern: array of Boolean): string;
var
  Seen: TStringList;
  Files: TStringArray;
  FileDirs: array of Integer;
  I, Idx, Other, N: Integer;
  Rec: TSearchRec;
  UnitName: string;
begin
  Result := '';
  Files := nil;
  FileDirs := nil;
  Seen := TStringList.Create;
  try
    Seen.Sorted := True;
    Seen.CaseSensitive := False;
    for I := 0 to High(Dirs) do
    begin
      if FindFirst(IncludeTrailingPathDelimiter(Dirs[I]) + AllFilesMask, faAnyFile, Rec) <> 0 then
        Continue;
      try
        repeat
          if ((Rec.Attr and faDirectory) <> 0) or not IsUnitFileName(Rec.Name) then
            Continue;
          UnitName := ChangeFileExt(Rec.Name, '');
          Idx := Seen.IndexOf(UnitName);
          if Idx < 0 then
          begin
            N := Length(Files);
            SetLength(Files, N + 1);
            SetLength(FileDirs, N + 1);
            Files[N] := IncludeTrailingPathDelimiter(Dirs[I]) + Rec.Name;
            FileDirs[N] := I;
            Seen.AddObject(UnitName, TObject(PtrInt(N)));
            Continue;
          end;
          Other := Integer(PtrInt(Seen.Objects[Idx]));
          if (FileDirs[Other] = I) or not (FromPattern[FileDirs[Other]] or FromPattern[I]) then
            Continue;
          Exit(Format('Unit `%s` exists twice in the directories of `%s`: `%s` and `%s`. Free Pascal ' +
            'would silently use the first one; leave one directory out with `excludePaths` (for example in ' +
            'a `targets` overlay).', [UnitName, FieldName, DisplayPath(BaseDir, Files[Other]),
            DisplayPath(BaseDir, IncludeTrailingPathDelimiter(Dirs[I]) + Rec.Name)]));
        until FindNext(Rec) <> 0;
      finally
        FindClose(Rec);
      end;
    end;
  finally
    Seen.Free;
  end;
end;
{$POP}

end.
