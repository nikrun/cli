unit nik.lsp.manifest;

interface

uses
  SysUtils, Classes,
  nik.manifest.types,
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.uri, nik.protocol.rpc.utf16, nik.protocol.rpc.lsp.documents;

function BuildManifestDocumentSymbols(ADoc: TLspDocument): TLspDocumentSymbolArray;

function ResolveManifestDefinitions(const AManifestPath: string; ADoc: TLspDocument;
  const APos: TLspPosition): TLspLocationArray;

function ResolveManifestHover(const AManifestPath: string; ADoc: TLspDocument;
  const APos: TLspPosition): TLspHover;

function ResolveManifestCompletions(const AManifestPath: string; ADoc: TLspDocument;
  const APos: TLspPosition; const ATriggerChar: string): TLspCompletionList;

function BuildManifestInlayHints(const ManifestPath: string; Doc: TLspDocument;
  const Range: TLspRange): TLspInlayHintArray;

{$push}{$warn 6018 off}
function BuildManifestPathDiagnostics(const ManifestPath: string; Doc: TLspDocument;
  const Parsed: TParsedManifest; const ProfileName: string): TLspDiagnosticArray;

implementation

uses
  nik.types, nik.host, nik.platform, nik.paths, nik.fs, nik.archive,
  nik.sdk, nik.sdk.remote.index, nik.sdk.remote, nik.sdk.component.compiler, nik.sdk.resolve, nik.pkg.types, nik.pkg.lock, nik.fetch.cache,
  nik.manifest.resolve, nik.manifest.schema, nik.manifest.kind, nik.lsp.yamlstack, nik.paths.patterns;

type
  TYamlCursorRole = (
    ycrNone,
    ycrKey,
    ycrScalarValue,
    ycrSeqItem
  );

  TYamlLogicalLine = record
    IsBlank: Boolean;
    Indent: Integer;
    EffectiveLen: Integer;    // Length excluding trailing # comment
    TrimRightEnd: Integer;    // Last non-whitespace byte <= EffectiveLen
    CommentStartByte: Integer; // 0 when no trailing comment
    IsSeqItem: Boolean;
    DashByte: Integer;
    SeqValStartByte: Integer;
    HasColon: Boolean;
    ColonByte: Integer;
    KeyStartByte: Integer;
    KeyEndByte: Integer;
    KeyName: string;
    ValStartByte: Integer;    // 0 when nothing after colon
    ValEndByte: Integer;
  end;

  TYamlCursorContext = record
    Valid: Boolean;
    InComment: Boolean;
    Role: TYamlCursorRole;
    RootArtifact: string;     // 'program', 'library', 'package', 'template', or ''
    IsOverlay: Boolean;       // True inside test, targets.*, or profiles.*
    ParentPath: string;       // Raw dot-separated ancestor keys
    CanonicalParent: string;  // Normalized scope ('root', 'artifact', 'test', 'targets', 'profiles', 'subOverlay', 'toolchain', 'build', 'warnings', 'dependencies', 'depMapping', 'windows', 'windows.info', 'windows.manifest')
    CurrentKey: string;       // Key on current line (for ycrKey or ycrScalarValue)
    InlineScalarValue: string; // Unquoted scalar value on current line when HasColonOnLine is True
    CanonicalField: string;   // Normalized field identifier (e.g. 'toolchain.fpc', 'build.mode', 'root.program')
    TokenText: string;        // Unquoted token at cursor
    IsQuotedToken: Boolean;   // True if cursor is inside '...' or "..."
    HasColonOnLine: Boolean;  // True if key line already has ':'
    IsFirstListElement: Boolean;
    TriggeredRightAfterDelim: Boolean; // True right after ': ', '- ', or ', '
    TokenRange: TLspRange;    // Range of the hovered/completed token (excluding quotes when quoted)
    ReplaceRange: TLspRange;  // Range to replace in CompletionItem.TextEdit
    ExistingKeys: TStringArray;
  end;

  TSdkVersionCandidate = record
    Version: string;
    HasInstalled: Boolean;
    Installed: TInstalledCompiler;
    HasRemote: Boolean;
    Remote: TRemoteCompilerEntry;
    UpdateAvailable: Boolean;
  end;
  TSdkVersionCandidateArray = array of TSdkVersionCandidate;

function StripQuotes(const ARaw: string; out AWasQuoted: Boolean): string;
var
  S: string;
begin
  AWasQuoted := False;
  S := Trim(ARaw);
  if (Length(S) >= 2) and
     (((S[1] = '"') and (S[Length(S)] = '"')) or
      ((S[1] = '''') and (S[Length(S)] = ''''))) then
  begin
    AWasQuoted := True;
    Result := Copy(S, 2, Length(S) - 2);
  end
  else if (Length(S) >= 1) and ((S[1] = '"') or (S[1] = '''')) then
  begin
    AWasQuoted := True;
    Result := Copy(S, 2, MaxInt);
  end
  else
    Result := S;
end;

function ParseYamlLogicalLine(const ARawLine: string): TYamlLogicalLine;
var
  Len, I: Integer;
  InSingle, InDouble: Boolean;
  DummyQuoted: Boolean;
begin
  Result := Default(TYamlLogicalLine);
  Len := Length(ARawLine);
  if Len = 0 then
  begin
    Result.IsBlank := True;
    Exit;
  end;

  // 1. Locate unquoted '#' comment (must be at start of line or preceded by whitespace)
  InSingle := False;
  InDouble := False;
  I := 1;
  while I <= Len do
  begin
    if InSingle then
    begin
      if ARawLine[I] = '''' then
      begin
        if (I + 1 <= Len) and (ARawLine[I + 1] = '''') then
          Inc(I)
        else
          InSingle := False;
      end;
    end
    else if InDouble then
    begin
      if (ARawLine[I] = '\') and (I + 1 <= Len) then
        Inc(I)
      else if ARawLine[I] = '"' then
        InDouble := False;
    end
    else
    begin
      if ARawLine[I] = '''' then
        InSingle := True
      else if ARawLine[I] = '"' then
        InDouble := True
      else if (ARawLine[I] = '#') and ((I = 1) or IsSpaceOrTab(ARawLine[I - 1])) then
      begin
        Result.CommentStartByte := I;
        Break;
      end;
    end;
    Inc(I);
  end;

  if Result.CommentStartByte > 0 then
    Result.EffectiveLen := Result.CommentStartByte - 1
  else
    Result.EffectiveLen := Len;

  // 2. Measure leading indentation & trailing non-whitespace boundary
  I := 1;
  while (I <= Result.EffectiveLen) and IsSpaceOrTab(ARawLine[I]) do
    Inc(I);
  Result.Indent := I - 1;

  Result.TrimRightEnd := Result.EffectiveLen;
  while (Result.TrimRightEnd > Result.Indent) and IsSpaceOrTab(ARawLine[Result.TrimRightEnd]) do
    Dec(Result.TrimRightEnd);

  if Result.Indent >= Result.TrimRightEnd then
  begin
    Result.IsBlank := True;
    Exit;
  end;

  // 3. Check for block sequence item ('-' at EOL or followed by space/tab)
  if (ARawLine[Result.Indent + 1] = '-') and
     ((Result.Indent + 1 = Result.TrimRightEnd) or IsSpaceOrTab(ARawLine[Result.Indent + 2])) then
  begin
    Result.IsSeqItem := True;
    Result.DashByte := Result.Indent + 1;
    I := Result.DashByte + 1;
    while (I <= Result.TrimRightEnd) and IsSpaceOrTab(ARawLine[I]) do
      Inc(I);
    if I <= Result.TrimRightEnd then
      Result.SeqValStartByte := I
    else
      Result.SeqValStartByte := 0;
    Exit;
  end;

  // 4. Locate first unquoted mapping colon (':' at TrimRightEnd or followed by space/tab)
  InSingle := False;
  InDouble := False;
  I := Result.Indent + 1;
  while I <= Result.TrimRightEnd do
  begin
    if InSingle then
    begin
      if ARawLine[I] = '''' then
      begin
        if (I + 1 <= Result.TrimRightEnd) and (ARawLine[I + 1] = '''') then
          Inc(I)
        else
          InSingle := False;
      end;
    end
    else if InDouble then
    begin
      if (ARawLine[I] = '\') and (I + 1 <= Result.TrimRightEnd) then
        Inc(I)
      else if ARawLine[I] = '"' then
        InDouble := False;
    end
    else
    begin
      if ARawLine[I] = '''' then
        InSingle := True
      else if ARawLine[I] = '"' then
        InDouble := True
      else if (ARawLine[I] = ':') and
              ((I = Result.TrimRightEnd) or IsSpaceOrTab(ARawLine[I + 1])) then
      begin
        Result.HasColon := True;
        Result.ColonByte := I;
        Break;
      end;
    end;
    Inc(I);
  end;

  if Result.HasColon then
  begin
    Result.KeyStartByte := Result.Indent + 1;
    Result.KeyEndByte := Result.ColonByte - 1;
    while (Result.KeyEndByte >= Result.KeyStartByte) and IsSpaceOrTab(ARawLine[Result.KeyEndByte]) do
      Dec(Result.KeyEndByte);
    if Result.KeyEndByte >= Result.KeyStartByte then
      Result.KeyName := StripQuotes(Copy(ARawLine, Result.KeyStartByte, Result.KeyEndByte - Result.KeyStartByte + 1), DummyQuoted)
    else
      Result.KeyName := '';

    I := Result.ColonByte + 1;
    while (I <= Result.TrimRightEnd) and IsSpaceOrTab(ARawLine[I]) do
      Inc(I);
    if I <= Result.TrimRightEnd then
    begin
      Result.ValStartByte := I;
      Result.ValEndByte := Result.TrimRightEnd;
    end;
  end
  else
  begin
    Result.KeyStartByte := Result.Indent + 1;
    Result.KeyEndByte := Result.TrimRightEnd;
    Result.KeyName := StripQuotes(Copy(ARawLine, Result.KeyStartByte, Result.KeyEndByte - Result.KeyStartByte + 1), DummyQuoted);
  end;
end;

function IsSequenceFieldKey(const AKey: string): Boolean;
begin
  Result :=
    (AKey = 'authors') or
    (AKey = 'modeSwitches') or
    (AKey = 'unitPaths') or
    (AKey = 'includePaths') or
    (AKey = 'libraryPaths') or
    (AKey = 'objectPaths') or
    (AKey = 'resourcePaths') or
    (AKey = 'excludePaths') or
    (AKey = 'defines') or
    (AKey = 'undefines') or
    (AKey = 'checks') or
    (AKey = 'suppress') or
    (AKey = 'linkLibraries') or
    (AKey = 'linkerArgs') or
    (AKey = 'fpcArgs') or
    (AKey = 'resources') or
    (AKey = 'flags') or
    (AKey = 'supportedOS');
end;

function IsEntryFileField(const ACanonicalField: string): Boolean;
begin
  Result :=
    (ACanonicalField = 'artifact.entry') or
    (ACanonicalField = 'subOverlay.entry');
end;

function IsDirectoryListField(const ACanonicalField: string): Boolean;
begin
  Result :=
    (ACanonicalField = 'build.unitPaths') or
    (ACanonicalField = 'build.includePaths') or
    (ACanonicalField = 'build.libraryPaths') or
    (ACanonicalField = 'build.objectPaths') or
    (ACanonicalField = 'build.resourcePaths') or
    (ACanonicalField = 'build.excludePaths');
end;

const
  { The most directories a hover or hint tooltip lists. }
  MaxListedFolders = 20;

function FolderCountText(Count: Integer): string;
begin
  if Count = 1 then
    Result := '1 folder'
  else
    Result := IntToStr(Count) + ' folders';
end;

{ Title, then the directories as a Markdown list, cut after MaxListedFolders. }
function FormatFolderList(const Title: string; const Dirs: TStringArray): string;
var
  I: Integer;
begin
  Result := Title;
  for I := 0 to High(Dirs) do
  begin
    if I = MaxListedFolders then
    begin
      Result := Result + #10 + '- … and ' + IntToStr(Length(Dirs) - MaxListedFolders) + ' more';
      Break;
    end;
    Result := Result + #10 + '- `' + Dirs[I] + '`';
  end;
end;

function SingleEntry(const Entry: string): TStringArray;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0] := Entry;
end;

{ The directories of Matched that are not in Kept: what excludePaths leaves out of a pattern's result. }
function LeftOutFolders(const Matched, Kept: TStringArray): TStringArray;
var
  I, K, N: Integer;
  Found: Boolean;
begin
  Result := nil;
  for I := 0 to High(Matched) do
  begin
    Found := False;
    for K := 0 to High(Kept) do
      if Kept[K] = Matched[I] then
      begin
        Found := True;
        Break;
      end;
    if not Found then
    begin
      N := Length(Result);
      SetLength(Result, N + 1);
      Result[N] := Matched[I];
    end;
  end;
end;

{ The hint of a pattern entry: the folders it adds to the search path after excludePaths ('→ 19 folders
  (1 excluded)'), 'no match' when it matches none. }
function PatternHintLabel(const Matched, Kept: TStringArray): string;
var
  LeftOut: Integer;
begin
  if Length(Matched) = 0 then
    Exit('no match');
  Result := '→ ' + FolderCountText(Length(Kept));
  LeftOut := Length(Matched) - Length(Kept);
  if LeftOut > 0 then
    Result := Result + ' (' + IntToStr(LeftOut) + ' excluded)';
end;

{ The folders Entry adds to the search path and, below them, those excludePaths leaves out. Title gets the
  entry as written ('`src/**`' or '**`src/**`**'). }
function PatternFoldersMarkdown(const Title: string; const Matched, Kept: TStringArray): string;
var
  LeftOut: TStringArray;
begin
  if Length(Matched) = 0 then
    Exit(Title + ' matches no directory.');
  Result := FormatFolderList(Title + ' adds ' + FolderCountText(Length(Kept)) + ':', Kept);
  LeftOut := LeftOutFolders(Matched, Kept);
  if Length(LeftOut) > 0 then
    Result := Result + #10#10 + FormatFolderList('Left out by `excludePaths`:', LeftOut);
end;

{ The excludePaths entries next to the search-path list that holds the item on line ItemLine. }
function SiblingExcludeEntries(Doc: TLspDocument; ItemLine: Integer): TStringArray; forward;

function IsMappingOnlyScopeAndKey(const ACanonicalParent, AKey: string): Boolean;
begin
  if (ACanonicalParent = 'root') and
     ((AKey = 'program') or (AKey = 'library') or (AKey = 'package') or (AKey = 'template')) then
    Exit(True);
  if ((ACanonicalParent = 'artifact') or (ACanonicalParent = 'test') or (ACanonicalParent = 'subOverlay')) and
     ((AKey = 'toolchain') or (AKey = 'build') or (AKey = 'dependencies') or
      (AKey = 'test') or (AKey = 'targets') or (AKey = 'profiles') or (AKey = 'windows')) then
    Exit(True);
  if (ACanonicalParent = 'build') and (AKey = 'warnings') then
    Exit(True);
  if (ACanonicalParent = 'windows') and ((AKey = 'info') or (AKey = 'manifest')) then
    Exit(True);
  if (ACanonicalParent = 'targets') or (ACanonicalParent = 'profiles') then
    Exit(True);
  Result := False;
end;

procedure SplitDotSegments(const APath: string; out ASegs: TStringArray);
var
  StartIdx, I, Count: Integer;
begin
  ASegs := nil;
  if APath = '' then
    Exit;
  Count := 0;
  StartIdx := 1;
  for I := 1 to Length(APath) do
    if APath[I] = '.' then
    begin
      SetLength(ASegs, Count + 1);
      ASegs[Count] := Copy(APath, StartIdx, I - StartIdx);
      Inc(Count);
      StartIdx := I + 1;
    end;
  SetLength(ASegs, Count + 1);
  ASegs[Count] := Copy(APath, StartIdx, MaxInt);
end;

procedure ClassifyManifestScope(const AParentPath: string;
  out ARootArtifact, ACanonicalParent: string; out AIsOverlay: Boolean);
var
  Segs: TStringArray;
  Idx, Rem: Integer;
begin
  ARootArtifact := '';
  ACanonicalParent := '';
  AIsOverlay := False;

  if AParentPath = '' then
  begin
    ACanonicalParent := 'root';
    Exit;
  end;

  SplitDotSegments(AParentPath, Segs);
  if Length(Segs) = 0 then
  begin
    ACanonicalParent := 'root';
    Exit;
  end;

  if (Segs[0] <> 'program') and (Segs[0] <> 'library') and
     (Segs[0] <> 'package') and (Segs[0] <> 'template') then
    Exit;

  ARootArtifact := Segs[0];
  if Length(Segs) = 1 then
  begin
    ACanonicalParent := 'artifact';
    Exit;
  end;

  Idx := 1;
  if Segs[1] = 'test' then
  begin
    AIsOverlay := True;
    if Length(Segs) = 2 then
    begin
      ACanonicalParent := 'test';
      Exit;
    end;
    Idx := 2;
  end
  else if (Segs[1] = 'targets') or (Segs[1] = 'profiles') then
  begin
    AIsOverlay := True;
    if Length(Segs) = 2 then
    begin
      ACanonicalParent := Segs[1];
      Exit;
    end;
    if Length(Segs) = 3 then
    begin
      ACanonicalParent := 'subOverlay';
      Exit;
    end;
    Idx := 3;
  end;

  Rem := Length(Segs) - Idx;
  if Rem = 1 then
  begin
    if Segs[Idx] = 'toolchain' then
      ACanonicalParent := 'toolchain'
    else if Segs[Idx] = 'build' then
      ACanonicalParent := 'build'
    else if Segs[Idx] = 'dependencies' then
      ACanonicalParent := 'dependencies'
    else if Segs[Idx] = 'windows' then
      ACanonicalParent := 'windows'
    else if IsSequenceFieldKey(Segs[Idx]) then
      ACanonicalParent := 'artifact.' + Segs[Idx];
  end
  else if Rem = 2 then
  begin
    if (Segs[Idx] = 'build') and (Segs[Idx + 1] = 'warnings') then
      ACanonicalParent := 'warnings'
    else if (Segs[Idx] = 'build') and IsSequenceFieldKey(Segs[Idx + 1]) then
      ACanonicalParent := 'build.' + Segs[Idx + 1]
    else if Segs[Idx] = 'dependencies' then
      ACanonicalParent := 'depMapping'
    else if (Segs[Idx] = 'windows') and
            ((Segs[Idx + 1] = 'info') or (Segs[Idx + 1] = 'manifest') or (Segs[Idx + 1] = 'resources')) then
      ACanonicalParent := 'windows.' + Segs[Idx + 1];
  end
  else if Rem = 3 then
  begin
    if (Segs[Idx] = 'build') and (Segs[Idx + 1] = 'warnings') and (Segs[Idx + 2] = 'suppress') then
      ACanonicalParent := 'warnings.suppress'
    else if (Segs[Idx] = 'dependencies') and
            ((Segs[Idx + 2] = 'unitPaths') or (Segs[Idx + 2] = 'includePaths')) then
      ACanonicalParent := 'depMapping.' + Segs[Idx + 2]
    else if (Segs[Idx] = 'windows') and
            (((Segs[Idx + 1] = 'info') and (Segs[Idx + 2] = 'flags')) or
             ((Segs[Idx + 1] = 'manifest') and (Segs[Idx + 2] = 'supportedOS'))) then
      ACanonicalParent := 'windows.' + Segs[Idx + 1] + '.' + Segs[Idx + 2];
  end;
end;

{ A scope that is a list ('build.unitPaths', 'windows.manifest.supportedOS'): its lines have no keys. The
  other scopes with a dot, 'windows.info' and 'windows.manifest', are mappings. }
function IsSequenceScope(const ACanonicalParent: string): Boolean;
begin
  Result := (Pos('.', ACanonicalParent) > 0) and
    (ACanonicalParent <> 'windows.info') and (ACanonicalParent <> 'windows.manifest');
end;

function MakeCanonicalField(const ACanonicalParent, AKey: string): string;
begin
  if ACanonicalParent = '' then
    Exit('');
  if AKey = '' then
    Exit(ACanonicalParent);
  Result := ACanonicalParent + '.' + AKey;
end;

function MakeLineRange(ALine: Integer; const ALineUtf8: string; AStartByte, AEndByteExclusive: Integer): TLspRange;
var
  StartCol, EndCol: Integer;
begin
  if AStartByte < 1 then
    AStartByte := 1;
  if AEndByteExclusive < AStartByte then
    AEndByteExclusive := AStartByte;
  StartCol := ByteIndexToUtf16Col(ALineUtf8, AStartByte);
  EndCol := ByteIndexToUtf16Col(ALineUtf8, AEndByteExclusive);
  Result := TLspRange.SingleLine(ALine, StartCol, EndCol);
end;

procedure ExtractTokenBoundsAndQuotes(const ALineUtf8: string; ALine, ARawStartByte, ARawEndByte, ACursorByte: Integer;
  out ATokenText: string; out AIsQuoted: Boolean; out ATokenRange, AReplaceRange: TLspRange);
var
  SByte, EByte: Integer;
begin
  AIsQuoted := False;
  SByte := ARawStartByte;
  EByte := ARawEndByte;
  while (SByte <= EByte) and IsSpaceOrTab(ALineUtf8[SByte]) do
    Inc(SByte);
  while (EByte >= SByte) and IsSpaceOrTab(ALineUtf8[EByte]) do
    Dec(EByte);

  if SByte > EByte then
  begin
    ATokenText := '';
    ATokenRange := MakeLineRange(ALine, ALineUtf8, ACursorByte, ACursorByte);
    AReplaceRange := ATokenRange;
    Exit;
  end;

  if (ALineUtf8[SByte] = '"') or (ALineUtf8[SByte] = '''') then
  begin
    AIsQuoted := True;
    if (EByte > SByte) and (ALineUtf8[EByte] = ALineUtf8[SByte]) then
    begin
      ATokenText := Copy(ALineUtf8, SByte + 1, EByte - SByte - 1);
      ATokenRange := MakeLineRange(ALine, ALineUtf8, SByte + 1, EByte);
      AReplaceRange := ATokenRange;
    end
    else
    begin
      ATokenText := Copy(ALineUtf8, SByte + 1, EByte - SByte);
      ATokenRange := MakeLineRange(ALine, ALineUtf8, SByte + 1, EByte + 1);
      AReplaceRange := ATokenRange;
    end;
  end
  else
  begin
    ATokenText := Copy(ALineUtf8, SByte, EByte - SByte + 1);
    ATokenRange := MakeLineRange(ALine, ALineUtf8, SByte, EByte + 1);
    AReplaceRange := ATokenRange;
  end;
end;

function TryCheckInlineBracketList(const ALineUtf8: string; ALine, AValStartByte, AEffectiveLen, ACursorByte: Integer;
  out ATokenText: string; out AIsQuoted, AIsFirstElem, ARightAfterDelim: Boolean;
  out ATokenRange, AReplaceRange: TLspRange): Boolean;
var
  I, OpenBracket, CloseBracket, SegStart, SegEnd, ItemIdx: Integer;
  InSingle, InDouble: Boolean;
begin
  Result := False;
  AIsQuoted := False;
  AIsFirstElem := True;
  ARightAfterDelim := False;
  if (AValStartByte <= 0) or (AValStartByte > AEffectiveLen) then
    Exit;
  if ALineUtf8[AValStartByte] <> '[' then
    Exit;

  OpenBracket := AValStartByte;
  if ACursorByte <= OpenBracket then
    Exit;

  CloseBracket := 0;
  InSingle := False;
  InDouble := False;
  for I := OpenBracket + 1 to AEffectiveLen do
  begin
    if InSingle then
    begin
      if ALineUtf8[I] = '''' then InSingle := False;
    end
    else if InDouble then
    begin
      if (ALineUtf8[I] = '\') and (I + 1 <= AEffectiveLen) then
        Continue;
      if ALineUtf8[I] = '"' then InDouble := False;
    end
    else
    begin
      if ALineUtf8[I] = '''' then InSingle := True
      else if ALineUtf8[I] = '"' then InDouble := True
      else if ALineUtf8[I] = ']' then
      begin
        CloseBracket := I;
        Break;
      end;
    end;
  end;

  if (CloseBracket > 0) and (ACursorByte > CloseBracket) then
    Exit;

  Result := True;
  SegStart := OpenBracket + 1;
  if CloseBracket > 0 then
    SegEnd := CloseBracket - 1
  else
    SegEnd := AEffectiveLen;

  // Split by unquoted ',' to find the segment containing ACursorByte
  ItemIdx := 0;
  InSingle := False;
  InDouble := False;
  for I := OpenBracket + 1 to SegEnd do
  begin
    if InSingle then
    begin
      if ALineUtf8[I] = '''' then InSingle := False;
    end
    else if InDouble then
    begin
      if ALineUtf8[I] = '"' then InDouble := False;
    end
    else
    begin
      if ALineUtf8[I] = '''' then InSingle := True
      else if ALineUtf8[I] = '"' then InDouble := True
      else if ALineUtf8[I] = ',' then
      begin
        if ACursorByte <= I then
        begin
          SegEnd := I - 1;
          Break;
        end;
        SegStart := I + 1;
        Inc(ItemIdx);
      end;
    end;
  end;

  AIsFirstElem := (ItemIdx = 0);
  I := ACursorByte - 1;
  while (I >= SegStart) and IsSpaceOrTab(ALineUtf8[I]) do
    Dec(I);
  if (I < SegStart) and (SegStart > OpenBracket + 1) then
    ARightAfterDelim := True;

  ExtractTokenBoundsAndQuotes(ALineUtf8, ALine, SegStart, SegEnd, ACursorByte,
    ATokenText, AIsQuoted, ATokenRange, AReplaceRange);
end;

procedure CollectSiblingKeysInMapping(ADoc: TLspDocument; AParentLine, ACursorLine, ATargetIndent: Integer;
  out AKeys: TStringArray);
var
  StartLine, L, Count, I: Integer;
  Parsed: TYamlLogicalLine;
  Exists: Boolean;
begin
  AKeys := nil;
  Count := 0;
  if AParentLine >= 0 then
    StartLine := AParentLine + 1
  else
    StartLine := 0;

  for L := StartLine to ADoc.LineCount - 1 do
  begin
    if L = ACursorLine then
      Continue;
    Parsed := ParseYamlLogicalLine(ADoc.GetLineText(L));
    if Parsed.IsBlank then
      Continue;
    if (AParentLine >= 0) and (Parsed.Indent < ATargetIndent) then
      Break;
    if (Parsed.Indent = ATargetIndent) and Parsed.HasColon and (Parsed.KeyName <> '') then
    begin
      Exists := False;
      for I := 0 to Count - 1 do
        if AKeys[I] = Parsed.KeyName then
        begin
          Exists := True;
          Break;
        end;
      if not Exists then
      begin
        SetLength(AKeys, Count + 1);
        AKeys[Count] := Parsed.KeyName;
        Inc(Count);
      end;
    end;
  end;
end;

function AnalyzeYamlCursorContext(ADoc: TLspDocument; const APos: TLspPosition): TYamlCursorContext;
var
  Stack: TYamlParentStack;
  L, CursorByte, EffectiveIndent, ParentLineIdx, CheckIdx: Integer;
  PriorLine, CurLine: TYamlLogicalLine;
  RawCurLine: string;
  DummyQuoted: Boolean;
begin
  Result := Default(TYamlCursorContext);
  if (ADoc = nil) or (APos.Line < 0) or (APos.Line >= ADoc.LineCount) then
    Exit;

  Stack.Clear;
  for L := 0 to APos.Line - 1 do
  begin
    PriorLine := ParseYamlLogicalLine(ADoc.GetLineText(L));
    if PriorLine.IsBlank or PriorLine.IsSeqItem then
      Continue;
    if PriorLine.HasColon and (PriorLine.KeyName <> '') then
    begin
      Stack.CloseForKey(PriorLine.Indent);
      Stack.Push(PriorLine.Indent, PriorLine.KeyName, L);
    end;
  end;

  RawCurLine := ADoc.GetLineText(APos.Line);
  CurLine := ParseYamlLogicalLine(RawCurLine);
  CursorByte := Utf16ColToByteIndex(RawCurLine, APos.Character);

  if (CurLine.CommentStartByte > 0) and (CursorByte > CurLine.CommentStartByte) then
  begin
    Result.InComment := True;
    Exit;
  end;

  if CurLine.IsBlank then
  begin
    EffectiveIndent := CursorByte - 1;
    if EffectiveIndent < 0 then
      EffectiveIndent := 0;
    Stack.CloseForKey(EffectiveIndent);
  end
  else if CurLine.IsSeqItem and (CursorByte > CurLine.Indent) then
  begin
    EffectiveIndent := CurLine.Indent;
    Stack.CloseForSeqItem(EffectiveIndent, @IsSequenceFieldKey);
  end
  else if CursorByte <= CurLine.Indent then
  begin
    EffectiveIndent := CursorByte - 1;
    if EffectiveIndent < 0 then
      EffectiveIndent := 0;
    Stack.CloseForKey(EffectiveIndent);
  end
  else
  begin
    EffectiveIndent := CurLine.Indent;
    Stack.CloseForKey(EffectiveIndent);
  end;

  Result.ParentPath := Stack.Path;
  ParentLineIdx := Stack.ParentLine;

  ClassifyManifestScope(Result.ParentPath, Result.RootArtifact, Result.CanonicalParent, Result.IsOverlay);
  if Result.CanonicalParent = '' then
    Exit;

  Result.Valid := True;

  if CurLine.IsSeqItem and (CursorByte > CurLine.Indent) then
  begin
    Result.Role := ycrSeqItem;
    Result.CanonicalField := MakeCanonicalField(Result.CanonicalParent, '');

    Result.IsFirstListElement := True;
    if ParentLineIdx >= 0 then
      for L := ParentLineIdx + 1 to APos.Line - 1 do
      begin
        PriorLine := ParseYamlLogicalLine(ADoc.GetLineText(L));
        if PriorLine.IsSeqItem then
        begin
          Result.IsFirstListElement := False;
          Break;
        end;
      end;

    CheckIdx := CursorByte - 1;
    while (CheckIdx > CurLine.DashByte) and IsSpaceOrTab(RawCurLine[CheckIdx]) do
      Dec(CheckIdx);
    Result.TriggeredRightAfterDelim := (CheckIdx = CurLine.DashByte) and (CursorByte > CurLine.DashByte + 1);

    if CurLine.SeqValStartByte > 0 then
      ExtractTokenBoundsAndQuotes(RawCurLine, APos.Line, CurLine.SeqValStartByte, CurLine.TrimRightEnd, CursorByte,
        Result.TokenText, Result.IsQuotedToken, Result.TokenRange, Result.ReplaceRange)
    else
    begin
      Result.TokenText := '';
      Result.TokenRange := MakeLineRange(APos.Line, RawCurLine, CursorByte, CursorByte);
      Result.ReplaceRange := Result.TokenRange;
    end;
    Exit;
  end;

  if (not CurLine.IsBlank) and (CursorByte > CurLine.Indent) and CurLine.HasColon then
  begin
    Result.CurrentKey := CurLine.KeyName;
    Result.HasColonOnLine := True;
    if CurLine.ValStartByte > 0 then
      Result.InlineScalarValue := StripQuotes(
        Copy(RawCurLine, CurLine.ValStartByte, CurLine.ValEndByte - CurLine.ValStartByte + 1), DummyQuoted);

    if CursorByte <= CurLine.ColonByte then
    begin
      Result.Role := ycrKey;
      Result.CanonicalField := MakeCanonicalField(Result.CanonicalParent, Result.CurrentKey);
      ExtractTokenBoundsAndQuotes(RawCurLine, APos.Line, CurLine.KeyStartByte, CurLine.KeyEndByte, CursorByte,
        Result.TokenText, Result.IsQuotedToken, Result.TokenRange, Result.ReplaceRange);
      CollectSiblingKeysInMapping(ADoc, ParentLineIdx, APos.Line, EffectiveIndent, Result.ExistingKeys);
    end
    else
    begin
      Result.CanonicalField := MakeCanonicalField(Result.CanonicalParent, Result.CurrentKey);
      if TryCheckInlineBracketList(RawCurLine, APos.Line, CurLine.ValStartByte, CurLine.EffectiveLen, CursorByte,
           Result.TokenText, Result.IsQuotedToken, Result.IsFirstListElement, Result.TriggeredRightAfterDelim,
           Result.TokenRange, Result.ReplaceRange) then
      begin
        Result.Role := ycrSeqItem;
        Exit;
      end;

      if IsMappingOnlyScopeAndKey(Result.CanonicalParent, Result.CurrentKey) then
      begin
        Result.Role := ycrNone;
        Exit;
      end;

      Result.Role := ycrScalarValue;
      CheckIdx := CursorByte - 1;
      while (CheckIdx > CurLine.ColonByte) and IsSpaceOrTab(RawCurLine[CheckIdx]) do
        Dec(CheckIdx);
      Result.TriggeredRightAfterDelim := (CheckIdx = CurLine.ColonByte) and (CursorByte > CurLine.ColonByte + 1);

      if CurLine.ValStartByte > 0 then
        ExtractTokenBoundsAndQuotes(RawCurLine, APos.Line, CurLine.ValStartByte, CurLine.ValEndByte, CursorByte,
          Result.TokenText, Result.IsQuotedToken, Result.TokenRange, Result.ReplaceRange)
      else
      begin
        Result.TokenText := '';
        Result.TokenRange := MakeLineRange(APos.Line, RawCurLine, CursorByte, CursorByte);
        Result.ReplaceRange := Result.TokenRange;
      end;
    end;
    Exit;
  end;

  if IsSequenceScope(Result.CanonicalParent) then
  begin
    Result.Valid := False;
    Exit;
  end;

  Result.Role := ycrKey;
  Result.HasColonOnLine := False;
  if (not CurLine.IsBlank) and (CursorByte > CurLine.Indent) then
  begin
    Result.CurrentKey := CurLine.KeyName;
    Result.CanonicalField := MakeCanonicalField(Result.CanonicalParent, Result.CurrentKey);
    ExtractTokenBoundsAndQuotes(RawCurLine, APos.Line, CurLine.KeyStartByte, CurLine.KeyEndByte, CursorByte,
      Result.TokenText, Result.IsQuotedToken, Result.TokenRange, Result.ReplaceRange);
  end
  else
  begin
    Result.CurrentKey := '';
    Result.CanonicalField := Result.CanonicalParent;
    Result.TokenText := '';
    Result.TokenRange := MakeLineRange(APos.Line, RawCurLine, CursorByte, CursorByte);
    Result.ReplaceRange := Result.TokenRange;
  end;
  CollectSiblingKeysInMapping(ADoc, ParentLineIdx, APos.Line, EffectiveIndent, Result.ExistingKeys);
end;

{ ---------------------------------------------------------------------------
  Dynamic SDK Discovery & Status Helpers (Step 2)
  --------------------------------------------------------------------------- }

function MatchesHostPlatform(Cand: TPlatform): Boolean;
var
  Host: TPlatform;
begin
  Host := GetHostPlatform;
  Result := Cand.IsKnown and
    ((Cand = Host) or (Cand = Host.SdkFallbackHost));
end;

function ParseVerSortTuple(const AVer: string; out AMaj, AMin, APat: Integer): Boolean;
var
  D1, D2, E1, E2, E3: Integer;
  Rest: string;
begin
  Result := False;
  AMaj := 0;
  AMin := 0;
  APat := 0;
  D1 := Pos('.', AVer);
  if D1 <= 1 then Exit;
  Rest := Copy(AVer, D1 + 1, MaxInt);
  D2 := Pos('.', Rest);
  if D2 <= 1 then Exit;
  Val(Copy(AVer, 1, D1 - 1), AMaj, E1);
  Val(Copy(Rest, 1, D2 - 1), AMin, E2);
  Val(Copy(Rest, D2 + 1, MaxInt), APat, E3);
  Result := (E1 = 0) and (E2 = 0) and (E3 = 0);
end;

function CompareSdkCandidates(const A, B: TSdkVersionCandidate): Integer;
var
  MajA, MinA, PatA, MajB, MinB, PatB: Integer;
begin
  // Prefer locally installed SDKs first so immediate offline-ready toolchains sit at the top
  if A.HasInstalled <> B.HasInstalled then
  begin
    if A.HasInstalled then
      Exit(-1)
    else
      Exit(1);
  end;

  if ParseVerSortTuple(A.Version, MajA, MinA, PatA) and
     ParseVerSortTuple(B.Version, MajB, MinB, PatB) then
  begin
    if MajA <> MajB then Exit(MajB - MajA);
    if MinA <> MinB then Exit(MinB - MinA);
    if PatA <> PatB then Exit(PatB - PatA);
  end;
  Result := CompareText(B.Version, A.Version);
end;

function FindOrAddSdkVersionCandidate(var ACands: TSdkVersionCandidateArray; const AVer: string): Integer;
var
  K: Integer;
begin
  for K := 0 to High(ACands) do
    if SameText(ACands[K].Version, AVer) then
      Exit(K);
  Result := Length(ACands);
  SetLength(ACands, Result + 1);
  ACands[Result] := Default(TSdkVersionCandidate);
  ACands[Result].Version := AVer;
end;

function CollectSdkVersionCandidates: TSdkVersionCandidateArray;
const
  FALLBACK_VERSIONS: array[0..2] of string = ('3.3.1', '3.2.4', '3.2.2');
var
  InstalledList: TInstalledCompilerArray;
  RemoteIdx: TSdkIndex;
  HasRemote, DummyNeedsRefresh, UpdAvail: Boolean;
  I, J, Idx: Integer;
  MatchedInst: TInstalledCompiler;
  Tmp: TSdkVersionCandidate;
begin
  Result := nil;

  InstalledList := ListInstalledCompilers;
  HasRemote := TSdkRemoteIndex.TryLoadCached(RemoteIdx, DummyNeedsRefresh);

  // 1. Installed Compilers matching host platform
  for I := 0 to High(InstalledList) do
  begin
    if not IsExactFpcVersion(InstalledList[I].Manifest.FpcVersion) then
      Continue;
    if not MatchesHostPlatform(InstalledList[I].Manifest.HostPlatform) then
      Continue;

    Idx := FindOrAddSdkVersionCandidate(Result, InstalledList[I].Manifest.FpcVersion);
    // Prefer exact host CPU match over ARM64->x64 fallback
    if (not Result[Idx].HasInstalled) or
       (InstalledList[I].Manifest.HostPlatform = GetHostPlatform) then
    begin
      Result[Idx].HasInstalled := True;
      Result[Idx].Installed := InstalledList[I];
    end;
  end;

  // 2. Remote/cached index Compilers matching host platform
  if HasRemote then
  begin
    for I := 0 to High(RemoteIdx.Compilers) do
    begin
      if not IsExactFpcVersion(RemoteIdx.Compilers[I].FpcVersion) then
        Continue;
      if not MatchesHostPlatform(RemoteIdx.Compilers[I].HostPlatform) then
        Continue;

      Idx := FindOrAddSdkVersionCandidate(Result, RemoteIdx.Compilers[I].FpcVersion);
      if (not Result[Idx].HasRemote) or
         ((RemoteIdx.Compilers[I].HostPlatform = GetHostPlatform) and
          (Result[Idx].Remote.HostPlatform <> GetHostPlatform)) then
      begin
        Result[Idx].HasRemote := True;
        Result[Idx].Remote := RemoteIdx.Compilers[I];
        if MatchRemoteCompilerInstallState(InstalledList, RemoteIdx.Compilers[I], MatchedInst, UpdAvail) then
          Result[Idx].UpdateAvailable := UpdAvail;
      end;
    end;
  end;

  // 3. Offline cold-start fallback when neither installed SDKs nor cached index exist yet
  if Length(Result) = 0 then
  begin
    for I := Low(FALLBACK_VERSIONS) to High(FALLBACK_VERSIONS) do
      FindOrAddSdkVersionCandidate(Result, FALLBACK_VERSIONS[I]);
  end;

  // Sort candidates
  for I := 0 to High(Result) - 1 do
    for J := I + 1 to High(Result) do
      if CompareSdkCandidates(Result[J], Result[I]) < 0 then
      begin
        Tmp := Result[I];
        Result[I] := Result[J];
        Result[J] := Tmp;
      end;
end;

function FormatSizeMb(ASizeBytes: Int64): string;
begin
  if ASizeBytes <= 0 then
    Exit('');
  Result := Format('%.1f MB', [ASizeBytes / (1024.0 * 1024.0)]);
end;

function ShortCommitStr(const ACommit: string): string;
begin
  if Length(ACommit) > 8 then
    Result := Copy(ACommit, 1, 8)
  else
    Result := ACommit;
end;

function FormatSdkCandidateHoverSection(const Cand: TSdkVersionCandidate): string;
var
  SizeStr, CommitStr: string;
begin
  if Cand.HasInstalled then
  begin
    Result :=
      '**Compiler Status:** Installed locally (`' + Cand.Installed.Manifest.HostTriplet + '`)' + #10 +
      '- **Compiler ID:** `' + Cand.Installed.Manifest.Id + '`';
    if Cand.Installed.Manifest.GitCommit <> '' then
      Result := Result + #10 + '- **Compiler commit:** `' + ShortCommitStr(Cand.Installed.Manifest.GitCommit) + '`';
    Result := Result + #10 + '- **Path:** `' + NormalizeForwardSlashes(Cand.Installed.InstallPath) + '`';
    if Cand.UpdateAvailable and Cand.HasRemote then
      Result := Result + #10 + '- **Update available:** `' + Cand.Remote.Id + '` (run `nik sdk update ' + Cand.Version + '`)';
  end
  else if Cand.HasRemote then
  begin
    SizeStr := FormatSizeMb(Cand.Remote.SizeBytes);
    CommitStr := ShortCommitStr(Cand.Remote.GitCommit);
    Result :=
      '**Compiler Status:** Available online (`' + Cand.Remote.HostTriplet + '`, not yet installed locally)' + #10 +
      '- **Remote Compiler:** `' + Cand.Remote.Id + '`';
    if CommitStr <> '' then
      Result := Result + ' (`' + CommitStr + '`)';
    if SizeStr <> '' then
      Result := Result + ' — ' + SizeStr;
    Result := Result + #10 + '- **Provisioning:** Installed automatically on `nik build`, or via `nik sdk install ' + Cand.Version + '`.';
  end
  else
    Result :=
      '**Compiler Status:** Not installed locally (`' + GetNikrunCompilersDir + '`).' + #10 +
      '- Run `nik sdk install ' + Cand.Version + '` or `nik build` to download and verify this Compiler.';
end;

function DescribeSdkVersionForHover(ADoc: TLspDocument; const AVersion: string): string;
var
  Cands: TSdkVersionCandidateArray;
  I: Integer;
  FallbackCand: TSdkVersionCandidate;
begin
  Result := '';
  if not IsExactFpcVersion(AVersion) then
    Exit;
  Cands := CollectSdkVersionCandidates;
  for I := 0 to High(Cands) do
    if SameText(Cands[I].Version, AVersion) then
      Exit(FormatSdkCandidateHoverSection(Cands[I]));

  FallbackCand := Default(TSdkVersionCandidate);
  FallbackCand.Version := AVersion;
  Result := FormatSdkCandidateHoverSection(FallbackCand);
end;

{ ---------------------------------------------------------------------------
  Dependency & Path Resolution Helpers (Step 2)
  --------------------------------------------------------------------------- }

function ExtractUrlBaseBeforeAt(const ARawSpec: string): string;
var
  SchemePos, SlashPos, I: Integer;
begin
  Result := Trim(ARawSpec);
  SchemePos := Pos('://', Result);
  if SchemePos <= 0 then
    Exit('');
  SlashPos := Pos('/', Copy(Result, SchemePos + 3, MaxInt));
  if SlashPos <= 0 then
    Exit(Result);
  for I := Length(Result) downto SchemePos + 2 + SlashPos + 1 do
    if Result[I] = '@' then
      Exit(Copy(Result, 1, I - 1));
end;

// Whether a nik.lock entry is the package of a dependency URL. The URL in nik.lock is the spelling
// nik.yaml had when the entry was written; nik keeps the entry while the package id stays, as for an
// ssh:// URL that became https://, so the comparison goes by the repository and not by the text.
function LockEntryMatchesUrl(const Entry: TLockedPackage; const Url: string): Boolean;

  function RepoIdOf(const Raw: string; out Id: string): Boolean;
  var
    Err: string;
  begin
    Result := NormalizeRemoteUrlBase(Raw, True, Id, Err);
    if Result then
      Id := BuildGitPkgId(Id, '');
  end;

var
  EntryId, UrlId, Err: string;
begin
  case Entry.Kind of
    lpkGit:
      Result := RepoIdOf(Entry.Url, EntryId) and RepoIdOf(Url, UrlId) and (EntryId = UrlId);
    lpkArchive:
      Result := NormalizeRemoteUrlBase(Entry.Url, False, EntryId, Err) and
        NormalizeRemoteUrlBase(Url, False, UrlId, Err) and SameText(EntryId, UrlId);
  else
    Result := False;
  end;
end;

function DescribeDependencyLockStatus(const AManifestPath, ADepKey, AInlineScalar: string;
  ADoc: TLspDocument; AKeyLine: Integer): string;
var
  ProjDir, TargetUrl, TargetPath, ResolvedLocal, SubLineRaw: string;
  Lock: TLockFile;
  I, L, KeyIndent: Integer;
  Parsed: TYamlLogicalLine;
  DummyQuoted: Boolean;
begin
  Result := '';
  if AManifestPath = '' then
    Exit;
  ProjDir := ExtractFileDir(AManifestPath);
  if ProjDir = '' then
    Exit;

  TargetUrl := '';
  TargetPath := '';
  if AInlineScalar <> '' then
  begin
    if (Pos('://', AInlineScalar) > 0) then
      TargetUrl := ExtractUrlBaseBeforeAt(AInlineScalar)
    else
      TargetPath := AInlineScalar;
  end
  else if (ADoc <> nil) and (AKeyLine >= 0) and (AKeyLine < ADoc.LineCount) then
  begin
    KeyIndent := ParseYamlLogicalLine(ADoc.GetLineText(AKeyLine)).Indent;
    for L := AKeyLine + 1 to ADoc.LineCount - 1 do
    begin
      SubLineRaw := ADoc.GetLineText(L);
      Parsed := ParseYamlLogicalLine(SubLineRaw);
      if Parsed.IsBlank then
        Continue;
      if Parsed.Indent <= KeyIndent then
        Break;
      if Parsed.HasColon and (Parsed.ValStartByte > 0) then
      begin
        if Parsed.KeyName = 'url' then
          TargetUrl := StripQuotes(Copy(SubLineRaw, Parsed.ValStartByte, Parsed.ValEndByte - Parsed.ValStartByte + 1), DummyQuoted)
        else if Parsed.KeyName = 'path' then
          TargetPath := StripQuotes(Copy(SubLineRaw, Parsed.ValStartByte, Parsed.ValEndByte - Parsed.ValStartByte + 1), DummyQuoted);
      end;
    end;
  end;

  if TargetPath <> '' then
  begin
    ResolvedLocal := ResolveRelativePath(ProjDir, TargetPath);
    if DirectoryExists(ResolvedLocal) or FileExists(ResolvedLocal) then
      Result := '- **Local target:** `' + NormalizeForwardSlashes(ResolvedLocal) + '` *(exists)*'
    else
      Result := '- **Local target:** `' + NormalizeForwardSlashes(ResolvedLocal) + '` *(missing on disk)*';
  end;

  try
    Lock := LoadLockFile(ProjDir);
    if Lock.ExistsOnDisk and (TargetUrl <> '') then
    begin
      for I := 0 to High(Lock.Packages) do
        if LockEntryMatchesUrl(Lock.Packages[I], TargetUrl) then
        begin
          if Result <> '' then
            Result := Result + #10;
          if Lock.Packages[I].Version <> '' then
            Result := Result + '- **Locked (`nik.lock`):** `' + Lock.Packages[I].Version + '`'
          else if Lock.Packages[I].Tag <> '' then
            Result := Result + '- **Locked (`nik.lock`):** `tag: ' + Lock.Packages[I].Tag + '`'
          else if Lock.Packages[I].Branch <> '' then
            Result := Result + '- **Locked (`nik.lock`):** `branch: ' + Lock.Packages[I].Branch + '`'
          else
            Result := Result + '- **Locked (`nik.lock`):**';
          if Lock.Packages[I].Rev <> '' then
            Result := Result + ' (`' + ShortCommitStr(Lock.Packages[I].Rev) + '`)';
          if Lock.Packages[I].Integrity <> '' then
            Result := Result + #10 + '- **Integrity:** `' + Copy(Lock.Packages[I].Integrity, 1, 23) + '…`'
          else if Lock.Packages[I].Sha256 <> '' then
            Result := Result + #10 + '- **SHA-256:** `' + Copy(Lock.Packages[I].Sha256, 1, 16) + '…`';
          Break;
        end;
    end;
  except
    // Ignore malformed nik.lock during hover
  end;
end;

function ShouldSkipProjectDirName(const AName: string): Boolean;
begin
  Result :=
    (AName = '.') or (AName = '..') or
    ((Length(AName) > 0) and (AName[1] = '.')) or
    SameText(AName, 'node_modules') or
    SameText(AName, 'dist');
end;

function HasExtensionOf(const AFileName: string; const AExts: array of string): Boolean;
var
  Ext: string;
  I: Integer;
begin
  Ext := LowerCase(ExtractFileExt(AFileName));
  for I := 0 to High(AExts) do
    if Ext = AExts[I] then
      Exit(True);
  Result := False;
end;

procedure BuildRelativePathCompletions(const AManifestPath: string; const ACtx: TYamlCursorContext;
  AIncludePascalFiles, AIncludeArchives, ARequireDotPrefix: Boolean;
  const AFileExts: array of string; var AList: TLspCompletionList);
const
  MAX_PATH_ITEMS = 80;
var
  ProjDir, TypedSlash, DirPrefixSlash, SearchDir, EntryPath, RelCandidate, SubEntryPath: string;
  LastSlash, OutCount, I: Integer;
  Rec, SubRec: TSearchRec;
  IsDir: Boolean;
  Item: TLspCompletionItem;

  procedure AddPathItem(const ARelPath: string; AKind: TLspCompletionItemKind; const ADetail, ASortGroup: string);
  begin
    if OutCount >= MAX_PATH_ITEMS then
    begin
      // The client asks again as the user types instead of filtering a list that misses entries
      AList.IsIncomplete := True;
      Exit;
    end;
    Item := Default(TLspCompletionItem);
    Item.LabelText := ARelPath;
    Item.Kind := AKind;
    Item.Detail := ADetail;
    Item.SortText := ASortGroup + '_' + LowerCase(ARelPath);
    Item.FilterText := ARelPath;
    Item.HasTextEdit := True;
    Item.TextEdit := TLspTextEdit.Create(ACtx.ReplaceRange, ARelPath);
    SetLength(AList.Items, OutCount + 1);
    AList.Items[OutCount] := Item;
    Inc(OutCount);
  end;

begin
  if AManifestPath = '' then
    Exit;
  ProjDir := ExtractFileDir(AManifestPath);
  if (ProjDir = '') or (not DirectoryExists(ProjDir)) then
    Exit;

  TypedSlash := NormalizeForwardSlashes(ACtx.TokenText);
  if ARequireDotPrefix and (TypedSlash <> '') and (TypedSlash[1] <> '.') then
    Exit;

  LastSlash := 0;
  for I := Length(TypedSlash) downto 1 do
    if TypedSlash[I] = '/' then
    begin
      LastSlash := I;
      Break;
    end;

  if LastSlash > 0 then
  begin
    DirPrefixSlash := Copy(TypedSlash, 1, LastSlash); // includes trailing '/'
    SearchDir := ResolveRelativePath(ProjDir, Copy(DirPrefixSlash, 1, Length(DirPrefixSlash) - 1));
  end
  else
  begin
    DirPrefixSlash := '';
    SearchDir := ProjDir;
  end;

  if not DirectoryExists(SearchDir) then
    Exit;

  OutCount := 0;
  if FindFirst(IncludeTrailingPathDelimiter(SearchDir) + AllFilesMask, faAnyFile, Rec) = 0 then
  begin
    try
      repeat
        if (Rec.Name = '.') or (Rec.Name = '..') then
          Continue;
        IsDir := (Rec.Attr and faDirectory) <> 0;
        if IsDir then
        begin
          if ShouldSkipProjectDirName(Rec.Name) then
            Continue;
          EntryPath := JoinPath(SearchDir, Rec.Name);
          if AIncludePascalFiles then
          begin
            // Suggest nested *.pas files one level deep immediately when typing 'entry: '
            if (DirPrefixSlash = '') and
               (FindFirst(IncludeTrailingPathDelimiter(EntryPath) + AllFilesMask, faAnyFile, SubRec) = 0) then
            begin
              try
                repeat
                  if ((SubRec.Attr and faDirectory) = 0) and IsPascalSourceFile(SubRec.Name) then
                  begin
                    SubEntryPath := Rec.Name + '/' + SubRec.Name;
                    AddPathItem(SubEntryPath, lcikFile, 'Pascal entry source', '00');
                  end;
                until FindNext(SubRec) <> 0;
              finally
                FindClose(SubRec);
              end;
            end;
            AddPathItem(DirPrefixSlash + Rec.Name + '/', lcikFolder, 'directory', '02');
          end
          else if Length(AFileExts) > 0 then
            // A file is wanted: a directory is a step on the way to it
            AddPathItem(DirPrefixSlash + Rec.Name + '/', lcikFolder, 'directory', '02')
          else
          begin
            RelCandidate := DirPrefixSlash + Rec.Name;
            if ARequireDotPrefix and (DirPrefixSlash = '') then
              RelCandidate := './' + Rec.Name;
            if ManifestInDir(EntryPath) <> '' then
              AddPathItem(RelCandidate, lcikFolder, 'local Nikrun package', '00')
            else
              AddPathItem(RelCandidate, lcikFolder, 'directory', '01');
          end;
        end
        else
        begin
          if AIncludePascalFiles and IsPascalSourceFile(Rec.Name) then
            AddPathItem(DirPrefixSlash + Rec.Name, lcikFile, 'Pascal entry source', '01')
          else if AIncludeArchives and IsSupportedArchivePath(Rec.Name) then
          begin
            RelCandidate := DirPrefixSlash + Rec.Name;
            if ARequireDotPrefix and (DirPrefixSlash = '') then
              RelCandidate := './' + Rec.Name;
            AddPathItem(RelCandidate, lcikFile, 'package archive', '01');
          end
          else if HasExtensionOf(Rec.Name, AFileExts) then
            AddPathItem(DirPrefixSlash + Rec.Name, lcikFile, 'file', '01');
        end;
      until FindNext(Rec) <> 0;
    finally
      FindClose(Rec);
    end;
  end;
end;

{ ---------------------------------------------------------------------------
  Schema Metadata Catalog (nik.yaml v1)
  --------------------------------------------------------------------------- }

{ Section of the manifest schema behind a cursor scope of AnalyzeYamlCursorContext. }
function TryManifestScopeOf(const ACanonicalParent, ARootArtifact: string; out AScope: TManifestScope): Boolean;
var
  IsTpl: Boolean;
begin
  Result := True;
  AScope := msDocRoot;
  IsTpl := (ARootArtifact = 'template');
  if ACanonicalParent = 'root' then
    AScope := msDocRoot
  else if (ACanonicalParent = 'artifact') and IsTpl then
    AScope := msTemplateRoot
  else if ACanonicalParent = 'artifact' then
    AScope := msArtifact
  else if ACanonicalParent = 'test' then
    AScope := msTest
  else if (ACanonicalParent = 'subOverlay') and IsTpl then
    AScope := msTemplateSub
  else if ACanonicalParent = 'subOverlay' then
    AScope := msSubOverlay
  else if ACanonicalParent = 'targets' then
    AScope := msTargets
  else if ACanonicalParent = 'toolchain' then
    AScope := msToolchain
  else if ACanonicalParent = 'build' then
    AScope := msBuild
  else if ACanonicalParent = 'warnings' then
    AScope := msWarnings
  else if ACanonicalParent = 'depMapping' then
    AScope := msDependency
  else if ACanonicalParent = 'windows' then
    AScope := msWindows
  else if ACanonicalParent = 'windows.info' then
    AScope := msWindowsInfo
  else if ACanonicalParent = 'windows.manifest' then
    AScope := msWindowsManifest
  else
    Result := False;
end;

{ The keys the manifest schema allows at the cursor, in schema order, with their documentation. }
function GetAllowedKeysForScope(const ACanonicalParent, ARootArtifact: string): TManifestKeySpecArray;
var
  Scope: TManifestScope;
  AllSpecs: TManifestKeySpecArray;
  I, Count: Integer;
  RootKind: TArtifactKindClass;
begin
  Result := nil;
  // Profile names are free; the built-in ones are offered
  if ACanonicalParent = 'profiles' then
  begin
    Result := ManifestBuiltInProfileSpecs;
    Exit;
  end;
  if not TryManifestScopeOf(ACanonicalParent, ARootArtifact, Scope) then
    Exit;

  AllSpecs := ManifestScopeKeySpecs(Scope);
  SetLength(Result, Length(AllSpecs));
  Count := 0;
  for I := 0 to High(AllSpecs) do
  begin
    if FindArtifactKind(ARootArtifact, RootKind) and not RootKind.AllowsKey(AllSpecs[I].Name) then
      Continue;
    Result[Count] := AllSpecs[I];
    Inc(Count);
  end;
  SetLength(Result, Count);
end;

function FormatKeyHoverMarkdown(const ASpec: TManifestKeySpec): string;
var
  MetaLine: string;
begin
  Result := '**`' + ASpec.Name + '`**';
  if ASpec.TypeLabel <> '' then
    Result := Result + ' — *' + ASpec.TypeLabel + '*';
  Result := Result + #10#10 + ASpec.Summary;

  MetaLine := '';
  if ASpec.DefaultLabel <> '' then
    MetaLine := '- **Default:** `' + ASpec.DefaultLabel + '`';
  if ASpec.FpcFlagLabel <> '' then
  begin
    if MetaLine <> '' then
      MetaLine := MetaLine + #10;
    MetaLine := MetaLine + '- **Compiler flag (`ppc*`):** `' + ASpec.FpcFlagLabel + '`';
  end;

  if MetaLine <> '' then
    Result := Result + #10#10 + MetaLine;

  if ASpec.DetailsMarkdown <> '' then
    Result := Result + #10#10 + ASpec.DetailsMarkdown;
end;

{ ---------------------------------------------------------------------------
  LSP Handlers: Hover, Completion, Go-to-Definition, DocumentSymbol
  --------------------------------------------------------------------------- }

function ResolveManifestHover(const AManifestPath: string; ADoc: TLspDocument;
  const APos: TLspPosition): TLspHover;
var
  Ctx: TYamlCursorContext;
  KeySpecs: TManifestKeySpecArray;
  EnumSpecs: TManifestEnumSpecArray;
  KeyCount, EnumCount, I: Integer;
  DynamicExtra, ProjDir, ResolvedPath: string;
  PatternDirs: TStringArray;
begin
  Result := Default(TLspHover);
  Ctx := AnalyzeYamlCursorContext(ADoc, APos);
  if (not Ctx.Valid) or Ctx.InComment or (Ctx.TokenText = '') then
    Exit;

  if Ctx.Role = ycrKey then
  begin
    if Ctx.CanonicalParent = 'dependencies' then
    begin
      Result.HasValue := True;
      Result.HasRange := True;
      Result.Range := Ctx.TokenRange;
      Result.Markdown :=
        '**`' + Ctx.TokenText + '`** — *dependency alias*' + #10#10 +
        'Local dependency identifier in `nik.yaml`. Maps to a `./` / `../` local path/archive, ' +
        'a `https://...@<semver|commit|branch|tag>` Git repository, or a `{ url, version, rev, branch, tag, path, subpath }` mapping.';
      DynamicExtra := DescribeDependencyLockStatus(AManifestPath, Ctx.TokenText, Ctx.InlineScalarValue, ADoc, APos.Line);
      if DynamicExtra <> '' then
        Result.Markdown := Result.Markdown + #10#10 + DynamicExtra;
      Exit;
    end;

    KeySpecs := GetAllowedKeysForScope(Ctx.CanonicalParent, Ctx.RootArtifact);
    KeyCount := Length(KeySpecs);
    for I := 0 to KeyCount - 1 do
      if KeySpecs[I].Name = Ctx.TokenText then
      begin
        Result.HasValue := True;
        Result.HasRange := True;
        Result.Range := Ctx.TokenRange;
        Result.Markdown := FormatKeyHoverMarkdown(KeySpecs[I]);
        if (Ctx.CanonicalField = 'toolchain.fpc') and (Ctx.InlineScalarValue <> '') then
        begin
          DynamicExtra := DescribeSdkVersionForHover(ADoc, Ctx.InlineScalarValue);
          if DynamicExtra <> '' then
            Result.Markdown := Result.Markdown + #10#10 + DynamicExtra;
        end;
        Exit;
      end;

    if Ctx.CanonicalParent = 'profiles' then
    begin
      Result.HasValue := True;
      Result.HasRange := True;
      Result.Range := Ctx.TokenRange;
      Result.Markdown :=
        '**`' + Ctx.TokenText + '`** — *custom build profile*' + #10#10 +
        'Named profile overlay selectable via `nik build -p ' + Ctx.TokenText + '` or `Nikrun: Select Active Profile` in `nikrun.nikrun`.';
      Exit;
    end;
    Exit;
  end;

  if (Ctx.Role = ycrScalarValue) or (Ctx.Role = ycrSeqItem) then
  begin
    // 1. Dynamic SDK version hover on toolchain.fpc: <version>
    if Ctx.CanonicalField = 'toolchain.fpc' then
    begin
      DynamicExtra := DescribeSdkVersionForHover(ADoc, Ctx.TokenText);
      if DynamicExtra <> '' then
      begin
        Result.HasValue := True;
        Result.HasRange := True;
        Result.Range := Ctx.TokenRange;
        Result.Markdown := '**Free Pascal `' + Ctx.TokenText + '`**' + #10#10 + DynamicExtra;
        Exit;
      end;
    end;

    // 2. Dynamic file/directory path hover on entry & search paths
    if (AManifestPath <> '') and
       (IsEntryFileField(Ctx.CanonicalField) or IsDirectoryListField(Ctx.CanonicalField) or
        (Ctx.CanonicalField = 'depMapping.path')) then
    begin
      ProjDir := ExtractFileDir(AManifestPath);
      if (ProjDir <> '') and (Ctx.TokenText <> '$reset') then
      begin
        ResolvedPath := ResolveRelativePath(ProjDir, Ctx.TokenText);
        Result.HasValue := True;
        Result.HasRange := True;
        Result.Range := Ctx.TokenRange;
        if IsDirectoryListField(Ctx.CanonicalField) and IsSearchPathPattern(Ctx.TokenText) then
        begin
          PatternDirs := MatchSearchPathPattern(ProjDir, Ctx.TokenText);
          if Ctx.CanonicalField = 'build.excludePaths' then
          begin
            if Length(PatternDirs) = 0 then
              Result.Markdown := '**`' + Ctx.TokenText + '`** matches no directory.'
            else
              Result.Markdown := FormatFolderList('**`' + Ctx.TokenText + '`** leaves out ' +
                FolderCountText(Length(PatternDirs)) + ', with everything below them:', PatternDirs);
          end
          else
            Result.Markdown := PatternFoldersMarkdown('**`' + Ctx.TokenText + '`**', PatternDirs,
              ExpandSearchPaths(ProjDir, SingleEntry(Ctx.TokenText), SiblingExcludeEntries(ADoc, APos.Line)).Paths);
        end
        else if IsDirectoryListField(Ctx.CanonicalField) then
        begin
          if DirectoryExists(ResolvedPath) then
            Result.Markdown := '**`' + Ctx.TokenText + '`**' + #10#10 +
              '- **Resolved path:** `' + NormalizeForwardSlashes(ResolvedPath) + '` *(exists)*'
          else if FileExists(ResolvedPath) then
            Result.Markdown := '**`' + Ctx.TokenText + '`**' + #10#10 +
              '- **Resolved path:** `' + NormalizeForwardSlashes(ResolvedPath) + '` *(file, expected directory)*'
          else
            Result.Markdown := '**`' + Ctx.TokenText + '`**' + #10#10 +
              '- **Resolved path:** `' + NormalizeForwardSlashes(ResolvedPath) + '` *(not found on disk)*';
        end
        else if FileExists(ResolvedPath) or DirectoryExists(ResolvedPath) then
          Result.Markdown := '**`' + Ctx.TokenText + '`**' + #10#10 +
            '- **Resolved path:** `' + NormalizeForwardSlashes(ResolvedPath) + '` *(exists)*'
        else
          Result.Markdown := '**`' + Ctx.TokenText + '`**' + #10#10 +
            '- **Resolved path:** `' + NormalizeForwardSlashes(ResolvedPath) + '` *(not found on disk)*';
        Exit;
      end;
    end;

    // 3. Dynamic compact dependency value hover
    if Ctx.CanonicalParent = 'dependencies' then
    begin
      DynamicExtra := DescribeDependencyLockStatus(AManifestPath, Ctx.CurrentKey, Ctx.TokenText, ADoc, APos.Line);
      if DynamicExtra <> '' then
      begin
        Result.HasValue := True;
        Result.HasRange := True;
        Result.Range := Ctx.TokenRange;
        Result.Markdown := '**Dependency `' + Ctx.CurrentKey + '`**' + #10#10 + DynamicExtra;
        Exit;
      end;
    end;

    // 4. Static Enum / ModeSwitch / Check value hover
    EnumSpecs := ManifestFieldEnumSpecs(Ctx.CanonicalField, True);
    EnumCount := Length(EnumSpecs);
    for I := 0 to EnumCount - 1 do
      if SameText(EnumSpecs[I].Value, Ctx.TokenText) then
      begin
        Result.HasValue := True;
        Result.HasRange := True;
        Result.Range := Ctx.TokenRange;
        Result.Markdown :=
          '**`' + EnumSpecs[I].Value + '`** — `' + EnumSpecs[I].Detail + '`' + #10#10 +
          EnumSpecs[I].Documentation;
        Exit;
      end;
  end;
end;

function ResolveManifestDefinitions(const AManifestPath: string; ADoc: TLspDocument;
  const APos: TLspPosition): TLspLocationArray;
var
  Ctx: TYamlCursorContext;
  ProjDir, CandidatePath, PkgManifest, TargetUrl, CacheDir, DummyCommit, DummyIntegrity: string;
  Lock: TLockFile;
  I: Integer;

  procedure EmitFileLocation(const ATargetFile: string);
  begin
    SetLength(Result, 1);
    Result[0] := TLspLocation.Create(FilePathToUri(ATargetFile), TLspRange.SingleLine(0, 0, 0));
  end;

  function TryResolvePackageDirManifest(const ADir: string; out AFoundManifest: string): Boolean;
  begin
    AFoundManifest := ManifestInDir(ADir);
    Result := AFoundManifest <> '';
  end;

begin
  Result := nil;
  if AManifestPath = '' then
    Exit;
  ProjDir := ExtractFileDir(AManifestPath);
  if ProjDir = '' then
    Exit;

  Ctx := AnalyzeYamlCursorContext(ADoc, APos);
  if (not Ctx.Valid) or Ctx.InComment or (Ctx.TokenText = '') then
    Exit;

  // 1. Go to Definition on entry: src/main.pas
  if (Ctx.Role = ycrScalarValue) and IsEntryFileField(Ctx.CanonicalField) then
  begin
    CandidatePath := ResolveRelativePath(ProjDir, Ctx.TokenText);
    if FileExists(CandidatePath) then
      EmitFileLocation(CandidatePath);
    Exit;
  end;

  // 2. Go to Definition on local dependency path ('path: ../pkg' or 'pkg: ../pkg')
  if ((Ctx.Role = ycrScalarValue) and (Ctx.CanonicalField = 'depMapping.path')) or
     ((Ctx.Role = ycrScalarValue) and (Ctx.CanonicalParent = 'dependencies') and (Pos('://', Ctx.TokenText) = 0)) then
  begin
    CandidatePath := ResolveRelativePath(ProjDir, Ctx.TokenText);
    if DirectoryExists(CandidatePath) and TryResolvePackageDirManifest(CandidatePath, PkgManifest) then
      EmitFileLocation(PkgManifest)
    else if FileExists(CandidatePath) then
      EmitFileLocation(CandidatePath);
    Exit;
  end;

  // 3. Go to Definition on remote dependency URL -> cached ~/.nikrun/cache/pkg/.../nik.yaml via nik.lock
  if ((Ctx.Role = ycrScalarValue) and (Ctx.CanonicalField = 'depMapping.url')) or
     ((Ctx.Role = ycrScalarValue) and (Ctx.CanonicalParent = 'dependencies') and (Pos('://', Ctx.TokenText) > 0)) then
  begin
    TargetUrl := ExtractUrlBaseBeforeAt(Ctx.TokenText);
    if TargetUrl = '' then
      TargetUrl := Ctx.TokenText;

    try
      Lock := LoadLockFile(ProjDir);
      if Lock.ExistsOnDisk then
        for I := 0 to High(Lock.Packages) do
          if LockEntryMatchesUrl(Lock.Packages[I], TargetUrl) then
          begin
            CacheDir := '';
            if (Lock.Packages[I].Kind = lpkGit) and (Lock.Packages[I].Rev <> '') then
              DefaultSourceCache.FindGitCommit(Lock.Packages[I].Url, Lock.Packages[I].Rev, DummyCommit, CacheDir, DummyIntegrity)
            else if (Lock.Packages[I].Kind = lpkArchive) and (Lock.Packages[I].Sha256 <> '') then
              DefaultSourceCache.FindArchive(Lock.Packages[I].Sha256, CacheDir);

            if CacheDir <> '' then
            begin
              if Lock.Packages[I].Subpath <> '' then
                CacheDir := JoinPath(CacheDir, Lock.Packages[I].Subpath);
              if TryResolvePackageDirManifest(CacheDir, PkgManifest) then
              begin
                EmitFileLocation(PkgManifest);
                Exit;
              end;
            end;
          end;
    except
      // Ignore lock lookup errors
    end;
  end;
end;

function ContainsKeyName(const AList: TStringArray; const AKey: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(AList) do
    if AList[I] = AKey then
      Exit(True);
  Result := False;
end;

function ResolveManifestCompletions(const AManifestPath: string; ADoc: TLspDocument;
  const APos: TLspPosition; const ATriggerChar: string): TLspCompletionList;
var
  Ctx: TYamlCursorContext;
  KeySpecs: TManifestKeySpecArray;
  EnumSpecs: TManifestEnumSpecArray;
  SdkCands: TSdkVersionCandidateArray;
  KeyCount, EnumCount, I, OutCount: Integer;
  Item: TLspCompletionItem;
  NewVal: string;
begin
  Result := Default(TLspCompletionList);
  Result.IsIncomplete := False;

  if (ATriggerChar = ':') or (ATriggerChar = '@') then
    Exit;

  Ctx := AnalyzeYamlCursorContext(ADoc, APos);
  if (not Ctx.Valid) or Ctx.InComment then
    Exit;

  if (ATriggerChar = ' ') and (not Ctx.TriggeredRightAfterDelim) then
    Exit;

  // 1. Key completions
  if Ctx.Role = ycrKey then
  begin
    if (ATriggerChar = '/') or (ATriggerChar = '.') then
      Exit;

    KeySpecs := GetAllowedKeysForScope(Ctx.CanonicalParent, Ctx.RootArtifact);
    KeyCount := Length(KeySpecs);
    if KeyCount <= 0 then
      Exit;

    OutCount := 0;
    SetLength(Result.Items, KeyCount);
    for I := 0 to KeyCount - 1 do
    begin
      if ContainsKeyName(Ctx.ExistingKeys, KeySpecs[I].Name) then
        Continue;
      if (Ctx.CanonicalParent = 'root') and
         ((KeySpecs[I].Name = 'program') or (KeySpecs[I].Name = 'library') or (KeySpecs[I].Name = 'package')) and
         (ContainsKeyName(Ctx.ExistingKeys, 'program') or
          ContainsKeyName(Ctx.ExistingKeys, 'library') or
          ContainsKeyName(Ctx.ExistingKeys, 'package')) then
        Continue;

      Item := Default(TLspCompletionItem);
      Item.LabelText := KeySpecs[I].Name;
      if KeySpecs[I].ValueKind = mvkMapping then
        Item.Kind := lcikModule
      else
        Item.Kind := lcikProperty;

      if KeySpecs[I].FpcFlagLabel <> '' then
        Item.Detail := KeySpecs[I].TypeLabel + ' (' + KeySpecs[I].FpcFlagLabel + ')'
      else
        Item.Detail := KeySpecs[I].TypeLabel;

      Item.DocumentationMarkdown := FormatKeyHoverMarkdown(KeySpecs[I]);
      Item.SortText := Format('%.2d_%s', [I, KeySpecs[I].Name]);
      Item.FilterText := KeySpecs[I].Name;

      if Ctx.HasColonOnLine or Ctx.IsQuotedToken then
        NewVal := KeySpecs[I].Name
      else if KeySpecs[I].ValueKind = mvkScalar then
        NewVal := KeySpecs[I].Name + ': '
      else
        NewVal := KeySpecs[I].Name + ':';

      Item.HasTextEdit := True;
      Item.TextEdit := TLspTextEdit.Create(Ctx.ReplaceRange, NewVal);
      Result.Items[OutCount] := Item;
      Inc(OutCount);
    end;
    SetLength(Result.Items, OutCount);
    Exit;
  end;

  // 2. Value & Sequence Item completions
  if (Ctx.Role = ycrScalarValue) or (Ctx.Role = ycrSeqItem) then
  begin
    // 2a. Dynamic Free Pascal SDK version completions (installed + cached/online index.json)
    if (Ctx.Role = ycrScalarValue) and (Ctx.CanonicalField = 'toolchain.fpc') then
    begin
      if ATriggerChar = '/' then
        Exit;
      SdkCands := CollectSdkVersionCandidates;
      SetLength(Result.Items, Length(SdkCands));
      for I := 0 to High(SdkCands) do
      begin
        Item := Default(TLspCompletionItem);
        Item.LabelText := SdkCands[I].Version;
        Item.Kind := lcikValue;
        if SdkCands[I].HasInstalled then
        begin
          if SdkCands[I].UpdateAvailable then
            Item.Detail := Format('Free Pascal %s — installed (%s, update available)',
              [SdkCands[I].Version, SdkCands[I].Installed.Manifest.HostTriplet])
          else
            Item.Detail := Format('Free Pascal %s — installed (%s)',
              [SdkCands[I].Version, SdkCands[I].Installed.Manifest.HostTriplet]);
        end
        else if SdkCands[I].HasRemote then
          Item.Detail := Format('Free Pascal %s — available online (%s)',
            [SdkCands[I].Version, SdkCands[I].Remote.HostTriplet])
        else
          Item.Detail := Format('Free Pascal %s', [SdkCands[I].Version]);

        Item.DocumentationMarkdown :=
          '**Free Pascal `' + SdkCands[I].Version + '`**' + #10#10 +
          FormatSdkCandidateHoverSection(SdkCands[I]);
        Item.SortText := Format('%.2d_%s', [I, SdkCands[I].Version]);
        Item.FilterText := SdkCands[I].Version;
        Item.HasTextEdit := True;
        Item.TextEdit := TLspTextEdit.Create(Ctx.ReplaceRange, SdkCands[I].Version);
        Result.Items[I] := Item;
      end;
      Exit;
    end;

    // 2b. Relative file/directory path completions
    if (Ctx.Role = ycrScalarValue) and IsEntryFileField(Ctx.CanonicalField) then
    begin
      BuildRelativePathCompletions(AManifestPath, Ctx, True, False, False, [], Result);
      Exit;
    end;

    if (Ctx.Role = ycrSeqItem) and IsDirectoryListField(Ctx.CanonicalField) then
    begin
      BuildRelativePathCompletions(AManifestPath, Ctx, False, False, False, [], Result);
      if Ctx.IsOverlay and Ctx.IsFirstListElement and (ATriggerChar <> '/') then
      begin
        Item := Default(TLspCompletionItem);
        Item.LabelText := '$reset';
        Item.Kind := lcikKeyword;
        Item.Detail := 'Overlay list reset';
        Item.DocumentationMarkdown := 'Clears inherited directories before appending subsequent paths.';
        Item.SortText := '99_$reset';
        Item.FilterText := '$reset';
        if Ctx.IsQuotedToken then
          NewVal := '$reset'
        else
          NewVal := '"$reset"';
        Item.HasTextEdit := True;
        Item.TextEdit := TLspTextEdit.Create(Ctx.ReplaceRange, NewVal);
        OutCount := Length(Result.Items);
        SetLength(Result.Items, OutCount + 1);
        Result.Items[OutCount] := Item;
      end;
      Exit;
    end;

    if (Ctx.Role = ycrScalarValue) and (Ctx.CanonicalField = 'windows.icon') then
    begin
      BuildRelativePathCompletions(AManifestPath, Ctx, False, False, False, ['.ico'], Result);
      Exit;
    end;

    if (Ctx.Role = ycrScalarValue) and (Ctx.CanonicalField = 'windows.manifest.file') then
    begin
      BuildRelativePathCompletions(AManifestPath, Ctx, False, False, False, ['.manifest', '.xml'], Result);
      Exit;
    end;

    if (Ctx.Role = ycrSeqItem) and (Ctx.CanonicalField = 'windows.resources') then
    begin
      BuildRelativePathCompletions(AManifestPath, Ctx, False, False, False, ['.rc', '.res'], Result);
      Exit;
    end;

    if (Ctx.Role = ycrScalarValue) and (Ctx.CanonicalField = 'depMapping.path') then
    begin
      BuildRelativePathCompletions(AManifestPath, Ctx, False, True, False, [], Result);
      Exit;
    end;

    if (Ctx.Role = ycrScalarValue) and (Ctx.CanonicalParent = 'dependencies') and
       ((Ctx.TokenText = '') or (Ctx.TokenText[1] = '.')) then
    begin
      BuildRelativePathCompletions(AManifestPath, Ctx, False, True, True, [], Result);
      Exit;
    end;

    if (ATriggerChar = '/') or (ATriggerChar = '.') then
      Exit;

    // 2c. Static Enum / ModeSwitch / Check / Boolean completions
    EnumSpecs := ManifestFieldEnumSpecs(Ctx.CanonicalField, Ctx.IsOverlay and Ctx.IsFirstListElement);
    EnumCount := Length(EnumSpecs);
    if EnumCount > 0 then
    begin
      OutCount := 0;
      SetLength(Result.Items, EnumCount);
      for I := 0 to EnumCount - 1 do
      begin
        Item := Default(TLspCompletionItem);
        Item.LabelText := EnumSpecs[I].Value;
        if EnumSpecs[I].Value = '$reset' then
          Item.Kind := lcikKeyword
        else
          Item.Kind := lcikEnumMember;
        Item.Detail := EnumSpecs[I].Detail;
        Item.DocumentationMarkdown := EnumSpecs[I].Documentation;
        Item.SortText := Format('%.2d_%s', [I, EnumSpecs[I].Value]);
        Item.FilterText := EnumSpecs[I].Value;

        if (EnumSpecs[I].Value = '$reset') and (not Ctx.IsQuotedToken) then
          NewVal := '"$reset"'
        else
          NewVal := EnumSpecs[I].Value;

        Item.HasTextEdit := True;
        Item.TextEdit := TLspTextEdit.Create(Ctx.ReplaceRange, NewVal);
        Result.Items[OutCount] := Item;
        Inc(OutCount);
      end;
      SetLength(Result.Items, OutCount);
      Exit;
    end;
  end;
end;

{ ---------------------------------------------------------------------------
  Hierarchical DocumentSymbol Outline for nik.yaml
  --------------------------------------------------------------------------- }

function BuildManifestDocumentSymbols(ADoc: TLspDocument): TLspDocumentSymbolArray;
type
  TSymFrame = record
    Indent: Integer;
    SymbolIdx: Integer;
  end;
var
  Frames: array of TSymFrame;
  FrameCount, SymCount, L, I: Integer;
  RawLine, ScalarDetail: string;
  Parsed: TYamlLogicalLine;
  Sym: TLspDocumentSymbol;
  DummyQuoted: Boolean;
begin
  Result := nil;
  if (ADoc = nil) or (ADoc.LineCount <= 0) then
    Exit;

  Frames := nil;
  FrameCount := 0;
  SymCount := 0;

  for L := 0 to ADoc.LineCount - 1 do
  begin
    RawLine := ADoc.GetLineText(L);
    Parsed := ParseYamlLogicalLine(RawLine);
    if Parsed.IsBlank or Parsed.IsSeqItem or (not Parsed.HasColon) or (Parsed.KeyName = '') then
      Continue;

    while (FrameCount > 0) and (Frames[FrameCount - 1].Indent >= Parsed.Indent) do
      Dec(FrameCount);

    Sym := Default(TLspDocumentSymbol);
    if FrameCount > 0 then
      Sym.ParentIndex := Frames[FrameCount - 1].SymbolIdx
    else
      Sym.ParentIndex := -1;

    Sym.Name := Parsed.KeyName;
    if Parsed.ValStartByte > 0 then
    begin
      ScalarDetail := StripQuotes(Copy(RawLine, Parsed.ValStartByte, Parsed.ValEndByte - Parsed.ValStartByte + 1), DummyQuoted);
      Sym.Detail := ScalarDetail;
      if (Length(ScalarDetail) >= 2) and (ScalarDetail[1] = '[') then
        Sym.Kind := lskArray
      else if SameText(ScalarDetail, 'true') or SameText(ScalarDetail, 'false') then
        Sym.Kind := lskBoolean
      else
        Sym.Kind := lskProperty;
    end
    else
    begin
      if (Sym.ParentIndex < 0) and
         ((Parsed.KeyName = 'program') or (Parsed.KeyName = 'library') or (Parsed.KeyName = 'package')) then
        Sym.Kind := lskPackage
      else if IsSequenceFieldKey(Parsed.KeyName) then
        Sym.Kind := lskArray
      else
        Sym.Kind := lskNamespace;
    end;

    Sym.SelectionRange := MakeLineRange(L, RawLine, Parsed.KeyStartByte, Parsed.KeyEndByte + 1);
    Sym.Range := MakeLineRange(L, RawLine, Parsed.KeyStartByte, Parsed.TrimRightEnd + 1);

    SetLength(Result, SymCount + 1);
    Result[SymCount] := Sym;

    for I := 0 to FrameCount - 1 do
      Result[Frames[I].SymbolIdx].Range.EndPos := Sym.Range.EndPos;

    SetLength(Frames, FrameCount + 1);
    Frames[FrameCount].Indent := Parsed.Indent;
    Frames[FrameCount].SymbolIdx := SymCount;
    Inc(FrameCount);
    Inc(SymCount);
  end;
end;

{ The hints of the search-path patterns: the folders each entry matches and, on the key, the folders of the
  whole list after excludePaths. }
function BuildManifestPatternHints(const ManifestPath: string; Doc: TLspDocument;
  const Range: TLspRange): TLspInlayHintArray; forward;

function BuildManifestInlayHints(const ManifestPath: string; Doc: TLspDocument;
  const Range: TLspRange): TLspInlayHintArray;
var
  Stack: TYamlParentStack;
  PatternHints: TLspInlayHintArray;
  L, I, HintCount: Integer;
  RawLine, ParentPath, RootArt, CanonParent, CanonField, ScalarVal: string;
  TargetUrl, ResolvedLocal, LabelStr, TooltipStr, ProjDir: string;
  Parsed: TYamlLogicalLine;
  IsOverlay, DummyQuoted, SdksLoaded, LockLoaded, FoundLock: Boolean;
  SdkCands: TSdkVersionCandidateArray;
  Lock: TLockFile;
  HintPos: TLspPosition;
  Hint: TLspInlayHint;

  procedure EnsureSdksLoaded;
  begin
    if SdksLoaded then
      Exit;
    SdksLoaded := True;
    SdkCands := CollectSdkVersionCandidates;
  end;

  procedure EnsureLockLoaded;
  begin
    if LockLoaded then
      Exit;
    LockLoaded := True;
    Lock := Default(TLockFile);
    if ProjDir = '' then
      Exit;
    try
      Lock := LoadLockFile(ProjDir);
    except
      Lock := Default(TLockFile);
    end;
  end;

  procedure EmitHint(const Pos: TLspPosition; const Text, Tooltip: string);
  begin
    if (Pos.Line < Range.StartPos.Line) or (Pos.Line > Range.EndPos.Line) then
      Exit;
    if (Pos.Line = Range.StartPos.Line) and (Pos.Character < Range.StartPos.Character) then
      Exit;
    if (Pos.Line = Range.EndPos.Line) and (Pos.Character > Range.EndPos.Character) then
      Exit;

    Hint := Default(TLspInlayHint);
    Hint.Position := Pos;
    Hint.LabelText := Text;
    Hint.Kind := lihkUnspecified;
    Hint.PaddingLeft := True;
    Hint.TooltipMarkdown := Tooltip;
    SetLength(Result, HintCount + 1);
    Result[HintCount] := Hint;
    Inc(HintCount);
  end;

begin
  Result := nil;
  if (Doc = nil) or (Doc.LineCount <= 0) then
    Exit;

  ProjDir := ExtractFileDir(ManifestPath);
  Stack.Clear;
  HintCount := 0;
  SdksLoaded := False;
  LockLoaded := False;
  SdkCands := nil;
  Lock := Default(TLockFile);

  for L := 0 to Doc.LineCount - 1 do
  begin
    RawLine := Doc.GetLineText(L);
    Parsed := ParseYamlLogicalLine(RawLine);
    if Parsed.IsBlank or Parsed.IsSeqItem or (not Parsed.HasColon) or (Parsed.KeyName = '') then
      Continue;

    Stack.CloseForKey(Parsed.Indent);

    ParentPath := Stack.Path;

    ClassifyManifestScope(ParentPath, RootArt, CanonParent, IsOverlay);
    CanonField := MakeCanonicalField(CanonParent, Parsed.KeyName);

    if (L >= Range.StartPos.Line) and (L <= Range.EndPos.Line) and (Parsed.ValStartByte > 0) then
    begin
      ScalarVal := StripQuotes(
        Copy(RawLine, Parsed.ValStartByte, Parsed.ValEndByte - Parsed.ValStartByte + 1),
        DummyQuoted
      );
      HintPos := TLspPosition.Create(L, ByteIndexToUtf16Col(RawLine, Parsed.TrimRightEnd + 1));

      if (CanonField = 'toolchain.fpc') and IsExactFpcVersion(ScalarVal) then
      begin
        EnsureSdksLoaded;
        LabelStr := 'not installed';
        TooltipStr := 'Run `nik sdk install ' + ScalarVal + '` or `nik build`.';
        for I := 0 to High(SdkCands) do
        begin
          if SameText(SdkCands[I].Version, ScalarVal) then
          begin
            if SdkCands[I].HasInstalled then
            begin
              if SdkCands[I].Installed.Manifest.HostTriplet <> '' then
                LabelStr := 'installed (' + SdkCands[I].Installed.Manifest.HostTriplet + ')'
              else
                LabelStr := 'installed';
              TooltipStr := FormatSdkCandidateHoverSection(SdkCands[I]);
            end
            else
              TooltipStr := FormatSdkCandidateHoverSection(SdkCands[I]);
            Break;
          end;
        end;
        EmitHint(HintPos, LabelStr, TooltipStr);
      end
      else if (CanonParent = 'dependencies') or
              ((CanonParent = 'depMapping') and ((Parsed.KeyName = 'url') or (Parsed.KeyName = 'path'))) then
      begin
        if Pos('://', ScalarVal) > 0 then
        begin
          TargetUrl := ExtractUrlBaseBeforeAt(ScalarVal);

          if TargetUrl <> '' then
          begin
            EnsureLockLoaded;
            FoundLock := False;
            if Lock.ExistsOnDisk then
            begin
              for I := 0 to High(Lock.Packages) do
              begin
                if LockEntryMatchesUrl(Lock.Packages[I], TargetUrl) then
                begin
                  FoundLock := True;
                  if Lock.Packages[I].Version <> '' then
                    LabelStr := 'locked: ' + Lock.Packages[I].Version
                  else if Lock.Packages[I].Tag <> '' then
                    LabelStr := 'locked: tag ' + Lock.Packages[I].Tag
                  else if Lock.Packages[I].Branch <> '' then
                    LabelStr := 'locked: branch ' + Lock.Packages[I].Branch
                  else if Lock.Packages[I].Rev <> '' then
                    LabelStr := 'locked: ' + ShortCommitStr(Lock.Packages[I].Rev)
                  else
                    LabelStr := 'locked';

                  TooltipStr := 'Locked in `nik.lock`';
                  if Lock.Packages[I].Rev <> '' then
                    TooltipStr := TooltipStr + ' (`' + ShortCommitStr(Lock.Packages[I].Rev) + '`)';
                  if Lock.Packages[I].Integrity <> '' then
                    TooltipStr := TooltipStr + #10 + 'Integrity: `' + Lock.Packages[I].Integrity + '`'
                  else if Lock.Packages[I].Sha256 <> '' then
                    TooltipStr := TooltipStr + #10 + 'SHA-256: `' + Lock.Packages[I].Sha256 + '`';
                  EmitHint(HintPos, LabelStr, TooltipStr);
                  Break;
                end;
              end;
              if not FoundLock then
                EmitHint(HintPos, 'not locked', 'Not yet recorded in `nik.lock`. Run `nik pkg fetch` or `nik build`.');
            end;
          end;
        end
        else if (ScalarVal <> '') and (ProjDir <> '') and
                ((CanonParent = 'dependencies') or (Parsed.KeyName = 'path')) then
        begin
          ResolvedLocal := ResolveRelativePath(ProjDir, ScalarVal);
          if DirectoryExists(ResolvedLocal) or FileExists(ResolvedLocal) then
            EmitHint(HintPos, 'local', 'Local path: `' + NormalizeForwardSlashes(ResolvedLocal) + '`')
          else
            EmitHint(HintPos, 'missing on disk', 'Missing local path: `' + NormalizeForwardSlashes(ResolvedLocal) + '`');
        end;
      end;
    end;

    // Push container key onto stack when it has no inline value (or mapping header)
    if Parsed.ValStartByte = 0 then
    begin
      Stack.Push(Parsed.Indent, Parsed.KeyName, L);
    end;
  end;

  PatternHints := BuildManifestPatternHints(ManifestPath, Doc, Range);
  for I := 0 to High(PatternHints) do
  begin
    SetLength(Result, HintCount + 1);
    Result[HintCount] := PatternHints[I];
    Inc(HintCount);
  end;
end;

type
  TIntBoundArray = array of Integer;

  TRawByteSlice = record
    StartByte: Integer;
    EndByte: Integer;
  end;
  TRawByteSliceArray = array of TRawByteSlice;

function ScalarCodePointToUtf8(CodePoint: Cardinal): string;
begin
  if CodePoint < $80 then
    Result := Chr(CodePoint)
  else if CodePoint < $800 then
    Result := Chr($C0 or (CodePoint shr 6)) + Chr($80 or (CodePoint and $3F))
  else if CodePoint < $10000 then
    Result := Chr($E0 or (CodePoint shr 12)) + Chr($80 or ((CodePoint shr 6) and $3F)) +
      Chr($80 or (CodePoint and $3F))
  else
    Result := Chr($F0 or (CodePoint shr 18)) + Chr($80 or ((CodePoint shr 12) and $3F)) +
      Chr($80 or ((CodePoint shr 6) and $3F)) + Chr($80 or (CodePoint and $3F));
end;

procedure DecodeYamlScalarWithByteMap(const RawLine: string; RawStartByte, RawEndByte: Integer;
  out Decoded: string; out MapStart, MapEndExcl: TIntBoundArray;
  out TokenStartByte, TokenEndByteExcl: Integer);
var
  S, E, I, J, Digits, OutLen: Integer;
  Esc: Char;
  CodePoint: Cardinal;
  Emitted: string;

  procedure AppendMappedBytes(const Bytes: string; SrcStart, SrcEndExcl: Integer);
  var
    K: Integer;
  begin
    if Bytes = '' then
      Exit;
    SetLength(MapStart, OutLen + Length(Bytes));
    SetLength(MapEndExcl, OutLen + Length(Bytes));
    for K := 1 to Length(Bytes) do
    begin
      MapStart[OutLen] := SrcStart;
      MapEndExcl[OutLen] := SrcEndExcl;
      Inc(OutLen);
    end;
    Decoded := Decoded + Bytes;
  end;

begin
  Decoded := '';
  MapStart := nil;
  MapEndExcl := nil;
  OutLen := 0;

  S := RawStartByte;
  E := RawEndByte;
  while (S <= E) and IsSpaceOrTab(RawLine[S]) do
    Inc(S);
  while (E >= S) and IsSpaceOrTab(RawLine[E]) do
    Dec(E);

  if S > E then
  begin
    TokenStartByte := RawStartByte;
    TokenEndByteExcl := RawStartByte;
    Exit;
  end;

  if (RawLine[S] = '''') and (E > S) and (RawLine[E] = '''') then
  begin
    TokenStartByte := S + 1;
    TokenEndByteExcl := E;
    I := S + 1;
    while I <= E - 1 do
    begin
      if (RawLine[I] = '''') and (I + 1 <= E - 1) and (RawLine[I + 1] = '''') then
      begin
        AppendMappedBytes('''', I, I + 2);
        Inc(I, 2);
      end
      else
      begin
        AppendMappedBytes(RawLine[I], I, I + 1);
        Inc(I);
      end;
    end;
    Exit;
  end;

  if (RawLine[S] = '"') and (E > S) and (RawLine[E] = '"') then
  begin
    TokenStartByte := S + 1;
    TokenEndByteExcl := E;
    I := S + 1;
    while I <= E - 1 do
    begin
      if (RawLine[I] = '\') and (I + 1 <= E - 1) then
      begin
        Esc := RawLine[I + 1];
        case Esc of
          '"':  begin AppendMappedBytes('"', I, I + 2); Inc(I, 2); end;
          '\':  begin AppendMappedBytes('\', I, I + 2); Inc(I, 2); end;
          '/':  begin AppendMappedBytes('/', I, I + 2); Inc(I, 2); end;
          ' ':  begin AppendMappedBytes(' ', I, I + 2); Inc(I, 2); end;
          #9, 't': begin AppendMappedBytes(#9, I, I + 2); Inc(I, 2); end;
          '0':  begin AppendMappedBytes(#0, I, I + 2); Inc(I, 2); end;
          'a':  begin AppendMappedBytes(#7, I, I + 2); Inc(I, 2); end;
          'b':  begin AppendMappedBytes(#8, I, I + 2); Inc(I, 2); end;
          'n':  begin AppendMappedBytes(#10, I, I + 2); Inc(I, 2); end;
          'v':  begin AppendMappedBytes(#11, I, I + 2); Inc(I, 2); end;
          'f':  begin AppendMappedBytes(#12, I, I + 2); Inc(I, 2); end;
          'r':  begin AppendMappedBytes(#13, I, I + 2); Inc(I, 2); end;
          'e':  begin AppendMappedBytes(#27, I, I + 2); Inc(I, 2); end;
          'N':  begin AppendMappedBytes(ScalarCodePointToUtf8($85), I, I + 2); Inc(I, 2); end;
          '_':  begin AppendMappedBytes(ScalarCodePointToUtf8($A0), I, I + 2); Inc(I, 2); end;
          'L':  begin AppendMappedBytes(ScalarCodePointToUtf8($2028), I, I + 2); Inc(I, 2); end;
          'P':  begin AppendMappedBytes(ScalarCodePointToUtf8($2029), I, I + 2); Inc(I, 2); end;
          'x', 'u', 'U':
            begin
              if Esc = 'x' then
                Digits := 2
              else if Esc = 'u' then
                Digits := 4
              else
                Digits := 8;
              if I + 1 + Digits <= E - 1 then
              begin
                CodePoint := 0;
                for J := I + 2 to I + 1 + Digits do
                begin
                  case RawLine[J] of
                    '0'..'9': CodePoint := CodePoint * 16 + Cardinal(Ord(RawLine[J]) - Ord('0'));
                    'a'..'f': CodePoint := CodePoint * 16 + Cardinal(Ord(RawLine[J]) - Ord('a') + 10);
                    'A'..'F': CodePoint := CodePoint * 16 + Cardinal(Ord(RawLine[J]) - Ord('A') + 10);
                  else
                    CodePoint := Ord('?');
                  end;
                end;
                Emitted := ScalarCodePointToUtf8(CodePoint);
                AppendMappedBytes(Emitted, I, I + 2 + Digits);
                Inc(I, 2 + Digits);
              end
              else
              begin
                AppendMappedBytes(RawLine[I], I, I + 1);
                Inc(I);
              end;
            end;
        else
          begin
            AppendMappedBytes(Esc, I, I + 2);
            Inc(I, 2);
          end;
        end;
      end
      else
      begin
        AppendMappedBytes(RawLine[I], I, I + 1);
        Inc(I);
      end;
    end;
    Exit;
  end;

  TokenStartByte := S;
  TokenEndByteExcl := E + 1;
  for I := S to E do
    AppendMappedBytes(RawLine[I], I, I + 1);
end;

{ True when a quote at RawLine[PosIdx] starts a quoted scalar inside a flow collection. }
function FlowQuoteStartsAt(const RawLine: string; PosIdx, InnerStart: Integer): Boolean;
var
  Prev: Integer;
begin
  Prev := PosIdx - 1;
  while (Prev >= InnerStart) and IsSpaceOrTab(RawLine[Prev]) do
    Dec(Prev);
  Result := (Prev < InnerStart) or (RawLine[Prev] in [',', '[', '{', ':']);
end;

function SplitFlowCollectionSlices(const RawLine: string; OpenByte, CloseByte: Integer): TRawByteSliceArray;
var
  InnerStart, InnerEnd, I, SegStart, DepthBracket, DepthBrace, Count, S, E: Integer;
  InSingle, InDouble: Boolean;
  Ch: Char;

  procedure PushSlice(FromByte, ToByte: Integer);
  begin
    S := FromByte;
    E := ToByte;
    while (S <= E) and IsSpaceOrTab(RawLine[S]) do
      Inc(S);
    while (E >= S) and IsSpaceOrTab(RawLine[E]) do
      Dec(E);
    if S <= E then
    begin
      SetLength(Result, Count + 1);
      Result[Count].StartByte := S;
      Result[Count].EndByte := E;
      Inc(Count);
    end;
  end;

begin
  Result := nil;
  InnerStart := OpenByte + 1;
  InnerEnd := CloseByte - 1;
  if InnerStart > InnerEnd then
    Exit;

  Count := 0;
  SegStart := InnerStart;
  InSingle := False;
  InDouble := False;
  DepthBracket := 0;
  DepthBrace := 0;
  I := InnerStart;
  while I <= InnerEnd do
  begin
    Ch := RawLine[I];
    if InSingle then
    begin
      if Ch = '''' then
      begin
        if (I < InnerEnd) and (RawLine[I + 1] = '''') then
          Inc(I)
        else
          InSingle := False;
      end;
    end
    else if InDouble then
    begin
      if (Ch = '\') and (I < InnerEnd) then
        Inc(I)
      else if Ch = '"' then
        InDouble := False;
    end
    else
    begin
      if (Ch = '''') and FlowQuoteStartsAt(RawLine, I, InnerStart) then
        InSingle := True
      else if (Ch = '"') and FlowQuoteStartsAt(RawLine, I, InnerStart) then
        InDouble := True
      else if Ch = '[' then
        Inc(DepthBracket)
      else if (Ch = ']') and (DepthBracket > 0) then
        Dec(DepthBracket)
      else if Ch = '{' then
        Inc(DepthBrace)
      else if (Ch = '}') and (DepthBrace > 0) then
        Dec(DepthBrace)
      else if (Ch = ',') and (DepthBracket = 0) and (DepthBrace = 0) then
      begin
        PushSlice(SegStart, I - 1);
        SegStart := I + 1;
      end;
    end;
    Inc(I);
  end;
  PushSlice(SegStart, InnerEnd);
end;

function SplitFlowKeyValueSlice(const RawLine: string; SliceStart, SliceEnd: Integer;
  out KeyName: string; out ValStart, ValEnd: Integer): Boolean;
var
  I, DepthBracket, DepthBrace, KS, KE: Integer;
  InSingle, InDouble, DummyQuoted: Boolean;
  Ch: Char;
begin
  Result := False;
  KeyName := '';
  ValStart := 0;
  ValEnd := 0;
  InSingle := False;
  InDouble := False;
  DepthBracket := 0;
  DepthBrace := 0;
  I := SliceStart;
  while I <= SliceEnd do
  begin
    Ch := RawLine[I];
    if InSingle then
    begin
      if Ch = '''' then
      begin
        if (I < SliceEnd) and (RawLine[I + 1] = '''') then
          Inc(I)
        else
          InSingle := False;
      end;
    end
    else if InDouble then
    begin
      if (Ch = '\') and (I < SliceEnd) then
        Inc(I)
      else if Ch = '"' then
        InDouble := False;
    end
    else
    begin
      if (Ch = '''') and FlowQuoteStartsAt(RawLine, I, SliceStart) then
        InSingle := True
      else if (Ch = '"') and FlowQuoteStartsAt(RawLine, I, SliceStart) then
        InDouble := True
      else if Ch = '[' then
        Inc(DepthBracket)
      else if (Ch = ']') and (DepthBracket > 0) then
        Dec(DepthBracket)
      else if Ch = '{' then
        Inc(DepthBrace)
      else if (Ch = '}') and (DepthBrace > 0) then
        Dec(DepthBrace)
      else if (Ch = ':') and (DepthBracket = 0) and (DepthBrace = 0) and
              ((I = SliceEnd) or IsSpaceOrTab(RawLine[I + 1])) then
      begin
        KS := SliceStart;
        KE := I - 1;
        while (KS <= KE) and IsSpaceOrTab(RawLine[KS]) do
          Inc(KS);
        while (KE >= KS) and IsSpaceOrTab(RawLine[KE]) do
          Dec(KE);
        if KS > KE then
          Exit(False);
        KeyName := StripQuotes(Copy(RawLine, KS, KE - KS + 1), DummyQuoted);
        ValStart := I + 1;
        ValEnd := SliceEnd;
        while (ValStart <= ValEnd) and IsSpaceOrTab(RawLine[ValStart]) do
          Inc(ValStart);
        while (ValEnd >= ValStart) and IsSpaceOrTab(RawLine[ValEnd]) do
          Dec(ValEnd);
        Exit(KeyName <> '');
      end;
    end;
    Inc(I);
  end;
end;

{$push}{$warn 6018 off}
function BuildManifestPathDiagnostics(const ManifestPath: string; Doc: TLspDocument;
  const Parsed: TParsedManifest; const ProfileName: string): TLspDiagnosticArray;
var
  ProjDir, EffProfile, ParentPath, RootArt, CanonParent, CanonField: string;
  MainTarget, TestTarget: TPlatform;
  Stack: TYamlParentStack;
  L, I, DiagCount: Integer;
  RawLine: string;
  LineInfo: TYamlLogicalLine;
  IsOverlay, LockLoaded: Boolean;
  Lock: TLockFile;
  PathSegs: TStringArray;
  Overlay: TManifestOverlay;
  OverlayActive: Boolean;

  function EffectiveTarget(ForTest: Boolean): TPlatform;
  var
    Spec: string;
    Candidate: TPlatform;
  begin
    Result := GetHostPlatform;
    try
      Spec := ResolveEffectiveTargetSpec(Parsed, EffProfile, ForTest);
      if (Spec <> '') and (not SameText(Spec, TargetNative)) and TPlatform.TryParse(Spec, Candidate) then
        Result := Candidate;
    except
      Result := GetHostPlatform;
    end;
  end;

  procedure EnsureLock;
  begin
    if LockLoaded then
      Exit;
    LockLoaded := True;
    Lock := Default(TLockFile);
    try
      Lock := LoadLockFile(ProjDir);
    except
      Lock := Default(TLockFile);
    end;
  end;

  function ResolveOverlayContext(const Segs: TStringArray; out OutOverlay: TManifestOverlay;
    out OutActive: Boolean): Boolean;
  var
    CanonSel: string;
    K: Integer;
  begin
    OutOverlay := Default(TManifestOverlay);
    OutActive := False;
    if Length(Segs) = 0 then
      Exit(False);
    if (Segs[0] <> 'program') and (Segs[0] <> 'library') and (Segs[0] <> 'package') then
      Exit(False);

    if (Length(Segs) >= 2) and (Segs[1] = 'test') then
    begin
      OutOverlay := Parsed.Test;
      OutActive := Parsed.HasTest;
      Exit(True);
    end;

    if (Length(Segs) >= 3) and (Segs[1] = 'targets') then
    begin
      CanonSel := LowerCase(ResolveTargetTripletAlias(Trim(Segs[2])));
      for K := 0 to High(Parsed.Targets) do
        if Parsed.Targets[K].Name = CanonSel then
        begin
          OutOverlay := Parsed.Targets[K].Overlay;
          Break;
        end;
      OutActive := TargetSelectorMatches(Segs[2], MainTarget) or
        (Parsed.HasTest and TargetSelectorMatches(Segs[2], TestTarget));
      Exit(True);
    end;

    if (Length(Segs) >= 3) and (Segs[1] = 'profiles') then
    begin
      for K := 0 to High(Parsed.Profiles) do
        if SameText(Parsed.Profiles[K].Name, Segs[2]) then
        begin
          OutOverlay := Parsed.Profiles[K].Overlay;
          Break;
        end;
      OutActive := True;
      Exit(True);
    end;

    OutOverlay := Parsed.Base;
    OutActive := True;
    Result := True;
  end;

  function FindDependencyInOverlay(const SearchOverlay: TManifestOverlay; const DepName: string;
    out DepSpec: TDependencySpec): Boolean;
  var
    K: Integer;
  begin
    DepSpec := Default(TDependencySpec);
    for K := 0 to High(SearchOverlay.Dependencies) do
      if SameText(SearchOverlay.Dependencies[K].Name, DepName) then
      begin
        DepSpec := SearchOverlay.Dependencies[K];
        Exit(True);
      end;
    for K := 0 to High(Parsed.Base.Dependencies) do
      if SameText(Parsed.Base.Dependencies[K].Name, DepName) then
      begin
        DepSpec := Parsed.Base.Dependencies[K];
        Exit(True);
      end;
    Result := False;
  end;

  function ResolveDepBaseDir(const SearchOverlay: TManifestOverlay; const DepName: string): string;
  var
    DepSpec: TDependencySpec;
    Candidate, CacheDir, DummyCommit, DummyIntegrity, Subpath: string;
    K: Integer;
  begin
    Result := '';
    if (DepName = '') or (not FindDependencyInOverlay(SearchOverlay, DepName, DepSpec)) then
      Exit;

    case DepSpec.Kind of
      dskLocalPath:
        begin
          Candidate := ResolveRelativePath(ProjDir, DepSpec.Path);
          if DepSpec.Subpath <> '' then
            Candidate := JoinPath(Candidate, DepSpec.Subpath);
          if DirectoryExists(Candidate) then
            Result := Candidate;
        end;
      dskGitRepo:
        begin
          EnsureLock;
          if not Lock.ExistsOnDisk then
            Exit;
          for K := 0 to High(Lock.Packages) do
            if (Lock.Packages[K].Kind = lpkGit) and (Lock.Packages[K].Rev <> '') and
               LockEntryMatchesUrl(Lock.Packages[K], DepSpec.Url) and
               ((DepSpec.Subpath = '') or SameText(Lock.Packages[K].Subpath, DepSpec.Subpath)) then
            begin
              CacheDir := '';
              if DefaultSourceCache.FindGitCommit(Lock.Packages[K].Url, Lock.Packages[K].Rev,
                   DummyCommit, CacheDir, DummyIntegrity) and (CacheDir <> '') then
              begin
                Subpath := DepSpec.Subpath;
                if Subpath = '' then
                  Subpath := Lock.Packages[K].Subpath;
                if Subpath <> '' then
                  CacheDir := JoinPath(CacheDir, Subpath);
                if DirectoryExists(CacheDir) then
                  Exit(CacheDir);
              end;
            end;
        end;
      dskArchiveUrl, dskLocalArchive:
        begin
          CacheDir := '';
          if (DepSpec.Sha256 <> '') and DefaultSourceCache.FindArchive(DepSpec.Sha256, CacheDir) then
          begin
            if DepSpec.Subpath <> '' then
              CacheDir := JoinPath(CacheDir, DepSpec.Subpath);
            if DirectoryExists(CacheDir) then
              Exit(CacheDir);
          end;
          EnsureLock;
          if not Lock.ExistsOnDisk then
            Exit;
          for K := 0 to High(Lock.Packages) do
            if (Lock.Packages[K].Kind = lpkArchive) and (Lock.Packages[K].Sha256 <> '') and
               (((DepSpec.Url <> '') and LockEntryMatchesUrl(Lock.Packages[K], DepSpec.Url)) or
                ((DepSpec.Path <> '') and SameText(Lock.Packages[K].Path, DepSpec.Path))) then
            begin
              CacheDir := '';
              if DefaultSourceCache.FindArchive(Lock.Packages[K].Sha256, CacheDir) and (CacheDir <> '') then
              begin
                Subpath := DepSpec.Subpath;
                if Subpath = '' then
                  Subpath := Lock.Packages[K].Subpath;
                if Subpath <> '' then
                  CacheDir := JoinPath(CacheDir, Subpath);
                if DirectoryExists(CacheDir) then
                  Exit(CacheDir);
              end;
            end;
        end;
    else
      Result := '';
    end;
  end;

  function ExtractDepNameFromSegs(const Segs: TStringArray): string;
  var
    Idx: Integer;
  begin
    Result := '';
    if Length(Segs) < 2 then
      Exit;
    Idx := 1;
    if Segs[1] = 'test' then
      Idx := 2
    else if (Segs[1] = 'targets') or (Segs[1] = 'profiles') then
      Idx := 3;
    if (Idx + 1 < Length(Segs)) and (Segs[Idx] = 'dependencies') then
      Result := Segs[Idx + 1];
  end;

  function ResolveFieldTarget(const Field, ExplicitDepName: string; const Segs: TStringArray;
    const CurOverlay: TManifestOverlay; out BaseDir, FieldLabel: string): Boolean;
  var
    DotPos: Integer;
    ShortField, DepName: string;
  begin
    BaseDir := '';
    FieldLabel := '';
    if IsDirectoryListField(Field) then
    begin
      BaseDir := ProjDir;
      DotPos := Pos('.', Field);
      if DotPos > 0 then
        FieldLabel := Copy(Field, DotPos + 1, MaxInt)
      else
        FieldLabel := Field;
      Exit(True);
    end;
    if (Field = 'depMapping.unitPaths') or (Field = 'depMapping.includePaths') or
       (Field = 'depMapping.excludePaths') then
    begin
      DepName := ExplicitDepName;
      if DepName = '' then
        DepName := ExtractDepNameFromSegs(Segs);
      if DepName = '' then
        Exit(False);
      BaseDir := ResolveDepBaseDir(CurOverlay, DepName);
      if BaseDir = '' then
        Exit(False);
      DotPos := Pos('.', Field);
      ShortField := Copy(Field, DotPos + 1, MaxInt);
      FieldLabel := 'dependencies.' + DepName + '.' + ShortField;
      Exit(True);
    end;
    Result := False;
  end;

  procedure CheckRawItemSlice(LineNo: Integer; const LineUtf8: string; StartByte, EndByte: Integer;
    const BaseDir, FieldLabel: string);
  var
    Decoded: string;
    MapStart, MapEndExcl: TIntBoundArray;
    TokStart, TokEndExcl: Integer;
    Check: TSearchDirectoryCheck;
    Diag: TLspDiagnostic;
  begin
    DecodeYamlScalarWithByteMap(LineUtf8, StartByte, EndByte, Decoded, MapStart, MapEndExcl, TokStart, TokEndExcl);
    if (Trim(Decoded) = '') or SameText(Trim(Decoded), '$reset') then
      Exit;

    if IsSearchPathPattern(Decoded) then
    begin
      if Length(MatchSearchPathPattern(BaseDir, Decoded)) > 0 then
        Exit;
      Diag := Default(TLspDiagnostic);
      Diag.Range := MakeLineRange(LineNo, LineUtf8, TokStart, TokEndExcl);
      Diag.Severity := ldsWarning;
      Diag.Source := 'nik.yaml';
      Diag.Message := Format('Pattern `%s` in `%s` matches no directory.', [Trim(Decoded), FieldLabel]);
      SetLength(Result, DiagCount + 1);
      Result[DiagCount] := Diag;
      Inc(DiagCount);
      Exit;
    end;

    Check := InspectSearchDirectoryPath(BaseDir, Decoded);
    if Check.Status = sdsOk then
      Exit;

    Diag := Default(TLspDiagnostic);
    if (Check.SegmentStartByte >= 1) and (Check.SegmentEndByte >= Check.SegmentStartByte) and
       (Check.SegmentEndByte <= Length(Decoded)) then
      Diag.Range := MakeLineRange(LineNo, LineUtf8,
        MapStart[Check.SegmentStartByte - 1], MapEndExcl[Check.SegmentEndByte - 1])
    else
      Diag.Range := MakeLineRange(LineNo, LineUtf8, TokStart, TokEndExcl);

    if Check.Status = sdsNotDirectory then
      Diag.Severity := ldsError
    else
      Diag.Severity := ldsWarning;
    Diag.Source := 'nik.yaml';
    Diag.Message := FormatSearchDirectoryMessage(FieldLabel, Decoded, Check);

    SetLength(Result, DiagCount + 1);
    Result[DiagCount] := Diag;
    Inc(DiagCount);
  end;

  procedure CheckFlowSequenceValue(LineNo: Integer; const LineUtf8: string; ValStart, ValEnd: Integer;
    const BaseDir, FieldLabel: string);
  var
    Items: TRawByteSliceArray;
    K: Integer;
  begin
    if (ValEnd > ValStart) and (LineUtf8[ValStart] = '[') and (LineUtf8[ValEnd] = ']') then
    begin
      Items := SplitFlowCollectionSlices(LineUtf8, ValStart, ValEnd);
      for K := 0 to High(Items) do
        CheckRawItemSlice(LineNo, LineUtf8, Items[K].StartByte, Items[K].EndByte, BaseDir, FieldLabel);
    end;
  end;

var
  BaseDir, FieldLabel, SubKey: string;
  MapEntries: TRawByteSliceArray;
  K, SubValStart, SubValEnd: Integer;
begin
  Result := nil;
  if (ManifestPath = '') or (Doc = nil) or (Doc.LineCount <= 0) then
    Exit;
  ProjDir := ExcludeTrailingPathDelimiter(ExtractFileDir(ExpandFileName(ManifestPath)));
  if (ProjDir = '') or (not DirectoryExists(ProjDir)) then
    Exit;

  EffProfile := Trim(ProfileName);
  if EffProfile = '' then
    EffProfile := DefaultProfileName;

  MainTarget := EffectiveTarget(False);
  TestTarget := EffectiveTarget(True);

  Stack.Clear;
  DiagCount := 0;
  LockLoaded := False;
  Lock := Default(TLockFile);

  for L := 0 to Doc.LineCount - 1 do
  begin
    RawLine := Doc.GetLineText(L);
    LineInfo := ParseYamlLogicalLine(RawLine);
    if LineInfo.IsBlank then
      Continue;

    if LineInfo.IsSeqItem then
    begin
      Stack.CloseForSeqItem(LineInfo.Indent, @IsSequenceFieldKey);

      if LineInfo.SeqValStartByte <= 0 then
        Continue;

      ParentPath := Stack.Path;

      ClassifyManifestScope(ParentPath, RootArt, CanonParent, IsOverlay);
      if (RootArt = '') or (RootArt = 'template') or (CanonParent = '') then
        Continue;

      SplitDotSegments(ParentPath, PathSegs);
      if (not ResolveOverlayContext(PathSegs, Overlay, OverlayActive)) or (not OverlayActive) then
        Continue;

      if ResolveFieldTarget(CanonParent, '', PathSegs, Overlay, BaseDir, FieldLabel) then
        CheckRawItemSlice(L, RawLine, LineInfo.SeqValStartByte, LineInfo.TrimRightEnd, BaseDir, FieldLabel);
      Continue;
    end;

    if (not LineInfo.HasColon) or (LineInfo.KeyName = '') then
      Continue;

    Stack.CloseForKey(LineInfo.Indent);

    ParentPath := Stack.Path;

    ClassifyManifestScope(ParentPath, RootArt, CanonParent, IsOverlay);
    CanonField := MakeCanonicalField(CanonParent, LineInfo.KeyName);

    if (LineInfo.ValStartByte > 0) and (RootArt <> '') and (RootArt <> 'template') then
    begin
      SplitDotSegments(ParentPath, PathSegs);
      if ResolveOverlayContext(PathSegs, Overlay, OverlayActive) and OverlayActive then
      begin
        if (RawLine[LineInfo.ValStartByte] = '[') and
           ResolveFieldTarget(CanonField, '', PathSegs, Overlay, BaseDir, FieldLabel) then
          CheckFlowSequenceValue(L, RawLine, LineInfo.ValStartByte, LineInfo.ValEndByte, BaseDir, FieldLabel)
        else if (CanonParent = 'dependencies') and (LineInfo.ValEndByte > LineInfo.ValStartByte) and
                (RawLine[LineInfo.ValStartByte] = '{') and (RawLine[LineInfo.ValEndByte] = '}') then
        begin
          MapEntries := SplitFlowCollectionSlices(RawLine, LineInfo.ValStartByte, LineInfo.ValEndByte);
          for K := 0 to High(MapEntries) do
            if SplitFlowKeyValueSlice(RawLine, MapEntries[K].StartByte, MapEntries[K].EndByte,
                 SubKey, SubValStart, SubValEnd) and
               ((SubKey = 'unitPaths') or (SubKey = 'includePaths') or (SubKey = 'excludePaths')) and
               ResolveFieldTarget('depMapping.' + SubKey, LineInfo.KeyName, PathSegs, Overlay,
                 BaseDir, FieldLabel) then
              CheckFlowSequenceValue(L, RawLine, SubValStart, SubValEnd, BaseDir, FieldLabel);
        end;
      end;
    end;

    if LineInfo.ValStartByte = 0 then
    begin
      Stack.Push(LineInfo.Indent, LineInfo.KeyName, L);
    end;
  end;
end;
{$pop}

type
  TListItem = record
    Text: string;
    Line: Integer;
    EndByte: Integer; // last byte of the item on Line
  end;
  TListItemArray = array of TListItem;

{ The items of the list under the key on line KeyLine: a flow list on that line, or the block items below it. }
function CollectListItems(Doc: TLspDocument; KeyLine: Integer; const Key: TYamlLogicalLine): TListItemArray;
var
  RawLine, Decoded: string;
  Slices: TRawByteSliceArray;
  MapStart, MapEndExcl: TIntBoundArray;
  TokStart, TokEndExcl, K, L, N: Integer;
  Item: TYamlLogicalLine;

  procedure Add(LineNo: Integer; const Text: string; EndByte: Integer);
  begin
    N := Length(Result);
    SetLength(Result, N + 1);
    Result[N].Text := Text;
    Result[N].Line := LineNo;
    Result[N].EndByte := EndByte;
  end;

begin
  Result := nil;
  RawLine := Doc.GetLineText(KeyLine);
  if Key.ValStartByte > 0 then
  begin
    if (Key.ValEndByte > Key.ValStartByte) and (RawLine[Key.ValStartByte] = '[') and
       (RawLine[Key.ValEndByte] = ']') then
    begin
      Slices := SplitFlowCollectionSlices(RawLine, Key.ValStartByte, Key.ValEndByte);
      for K := 0 to High(Slices) do
      begin
        DecodeYamlScalarWithByteMap(RawLine, Slices[K].StartByte, Slices[K].EndByte, Decoded, MapStart,
          MapEndExcl, TokStart, TokEndExcl);
        Add(KeyLine, Decoded, TokEndExcl - 1);
      end;
    end;
    Exit;
  end;
  for L := KeyLine + 1 to Doc.LineCount - 1 do
  begin
    RawLine := Doc.GetLineText(L);
    Item := ParseYamlLogicalLine(RawLine);
    if Item.IsBlank then
      Continue;
    if (not Item.IsSeqItem) or (Item.Indent < Key.Indent) then
      Break;
    if Item.SeqValStartByte <= 0 then
      Continue;
    DecodeYamlScalarWithByteMap(RawLine, Item.SeqValStartByte, Item.TrimRightEnd, Decoded, MapStart,
      MapEndExcl, TokStart, TokEndExcl);
    Add(L, Decoded, Item.TrimRightEnd);
  end;
end;

{ The items of the sibling key SiblingName of the key on line KeyLine (same mapping, same indent). }
function CollectSiblingListItems(Doc: TLspDocument; KeyLine, KeyIndent: Integer;
  const SiblingName: string): TListItemArray;
var
  L, First: Integer;
  Info: TYamlLogicalLine;
begin
  Result := nil;
  First := 0;
  for L := KeyLine - 1 downto 0 do
  begin
    Info := ParseYamlLogicalLine(Doc.GetLineText(L));
    if (not Info.IsBlank) and (not Info.IsSeqItem) and (Info.Indent < KeyIndent) then
    begin
      First := L + 1;
      Break;
    end;
  end;
  for L := First to Doc.LineCount - 1 do
  begin
    Info := ParseYamlLogicalLine(Doc.GetLineText(L));
    if Info.IsBlank or Info.IsSeqItem then
      Continue;
    if Info.Indent < KeyIndent then
      Break;
    if (Info.Indent = KeyIndent) and Info.HasColon and (Info.KeyName = SiblingName) then
      Exit(CollectListItems(Doc, L, Info));
  end;
end;

function ItemTexts(const Items: TListItemArray): TStringArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(Items));
  for I := 0 to High(Items) do
    Result[I] := Items[I].Text;
end;

function SiblingExcludeEntries(Doc: TLspDocument; ItemLine: Integer): TStringArray;
var
  KeyLine, L: Integer;
  Item, Key: TYamlLogicalLine;
begin
  // A flow list sits on its key line; a block item belongs to the nearest key above at its indent or less
  KeyLine := ItemLine;
  Item := ParseYamlLogicalLine(Doc.GetLineText(ItemLine));
  if Item.IsSeqItem then
    for L := ItemLine - 1 downto 0 do
    begin
      Key := ParseYamlLogicalLine(Doc.GetLineText(L));
      if (not Key.IsBlank) and (not Key.IsSeqItem) and (Key.Indent <= Item.Indent) then
      begin
        KeyLine := L;
        Break;
      end;
    end;
  Key := ParseYamlLogicalLine(Doc.GetLineText(KeyLine));
  Result := ItemTexts(CollectSiblingListItems(Doc, KeyLine, Key.Indent, 'excludePaths'));
end;

function BuildManifestPatternHints(const ManifestPath: string; Doc: TLspDocument;
  const Range: TLspRange): TLspInlayHintArray;
const
  PathListKeys: array[0..4] of string = ('unitPaths', 'includePaths', 'libraryPaths', 'objectPaths',
    'resourcePaths');
var
  ProjDir, RootArt, CanonParent, CanonField: string;
  Stack: TYamlParentStack;
  Parsed: TYamlLogicalLine;
  IsOverlay, AnyPattern: Boolean;
  Items, Excludes: TListItemArray;
  ExcludeEntries: TStringArray;
  Exp: TSearchPathExpansion;
  Removed: array of Integer;
  L, K, J: Integer;

  procedure EmitHint(LineNo, AfterByte: Integer; const Text, Tooltip: string);
  var
    Hint: TLspInlayHint;
    N: Integer;
  begin
    if (LineNo < Range.StartPos.Line) or (LineNo > Range.EndPos.Line) then
      Exit;
    Hint := Default(TLspInlayHint);
    Hint.Position := TLspPosition.Create(LineNo, ByteIndexToUtf16Col(Doc.GetLineText(LineNo), AfterByte + 1));
    Hint.LabelText := Text;
    Hint.Kind := lihkUnspecified;
    Hint.PaddingLeft := True;
    Hint.TooltipMarkdown := Tooltip;
    N := Length(Result);
    SetLength(Result, N + 1);
    Result[N] := Hint;
  end;

  function IsEntry(const Entry: string): Boolean;
  begin
    Result := (Trim(Entry) <> '') and (not SameText(Trim(Entry), '$reset'));
  end;

  { '→ 19 folders (1 excluded)' after a pattern of a search-path list: what reaches the compiler after
    excludePaths. A literal search path gets none. }
  procedure EmitPatternHint(const Item: TListItem; const ExcludeEntries: TStringArray);
  var
    Matched, Kept: TStringArray;
  begin
    if (not IsEntry(Item.Text)) or (not IsSearchPathPattern(Item.Text)) then
      Exit;
    Matched := MatchSearchPathPattern(ProjDir, Item.Text);
    Kept := ExpandSearchPaths(ProjDir, SingleEntry(Item.Text), ExcludeEntries).Paths;
    EmitHint(Item.Line, Item.EndByte, PatternHintLabel(Matched, Kept),
      PatternFoldersMarkdown('`' + Item.Text + '`', Matched, Kept));
  end;

begin
  Result := nil;
  if (ManifestPath = '') or (Doc = nil) then
    Exit;
  ProjDir := ExcludeTrailingPathDelimiter(ExtractFileDir(ExpandFileName(ManifestPath)));
  if (ProjDir = '') or (not DirectoryExists(ProjDir)) then
    Exit;
  Stack.Clear;
  for L := 0 to Doc.LineCount - 1 do
  begin
    Parsed := ParseYamlLogicalLine(Doc.GetLineText(L));
    if Parsed.IsBlank then
      Continue;
    if Parsed.IsSeqItem then
    begin
      Stack.CloseForSeqItem(Parsed.Indent, @IsSequenceFieldKey);
      Continue;
    end;
    if (not Parsed.HasColon) or (Parsed.KeyName = '') then
      Continue;
    Stack.CloseForKey(Parsed.Indent);
    ClassifyManifestScope(Stack.Path, RootArt, CanonParent, IsOverlay);
    CanonField := MakeCanonicalField(CanonParent, Parsed.KeyName);
    if (RootArt <> '') and (CanonField = 'build.excludePaths') then
    begin
      // '− 2 folders': what the entry takes out of the pattern results of the lists next to it
      Excludes := CollectListItems(Doc, L, Parsed);
      Removed := nil;
      SetLength(Removed, Length(Excludes));
      for J := 0 to High(PathListKeys) do
      begin
        Items := CollectSiblingListItems(Doc, L, Parsed.Indent, PathListKeys[J]);
        if Length(Items) = 0 then
          Continue;
        Exp := ExpandSearchPaths(ProjDir, ItemTexts(Items), ItemTexts(Excludes));
        for K := 0 to High(Excludes) do
          Inc(Removed[K], Exp.Excluded[K]);
      end;
      // A literal entry obviously leaves out its folder: only a pattern gets a count, every entry the warning
      for K := 0 to High(Excludes) do
        if IsEntry(Excludes[K].Text) then
        begin
          if Removed[K] = 0 then
            EmitHint(Excludes[K].Line, Excludes[K].EndByte, 'leaves out nothing',
              '`' + Excludes[K].Text + '` leaves out no directory found by a pattern.')
          else if IsSearchPathPattern(Excludes[K].Text) then
            EmitHint(Excludes[K].Line, Excludes[K].EndByte, '− ' + FolderCountText(Removed[K]),
              FormatFolderList('`' + Excludes[K].Text + '` leaves out, with everything below them:',
                MatchSearchPathPattern(ProjDir, Excludes[K].Text)));
        end;
    end
    else if (RootArt <> '') and IsDirectoryListField(CanonField) then
    begin
      Items := CollectListItems(Doc, L, Parsed);
      ExcludeEntries := ItemTexts(CollectSiblingListItems(Doc, L, Parsed.Indent, 'excludePaths'));
      AnyPattern := False;
      for K := 0 to High(Items) do
      begin
        EmitPatternHint(Items[K], ExcludeEntries);
        AnyPattern := AnyPattern or IsSearchPathPattern(Items[K].Text);
      end;
      // A list of one entry already has its hint
      if AnyPattern and (Length(Items) > 1) then
      begin
        Exp := ExpandSearchPaths(ProjDir, ItemTexts(Items), ExcludeEntries);
        EmitHint(L, Parsed.TrimRightEnd, '= ' + FolderCountText(Length(Exp.Paths)),
          FormatFolderList('The search directories of this list, after `excludePaths`:', Exp.Paths));
      end;
    end;
    if Parsed.ValStartByte = 0 then
      Stack.Push(Parsed.Indent, Parsed.KeyName, L);
  end;
end;

end.
