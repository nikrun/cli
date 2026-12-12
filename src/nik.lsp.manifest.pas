unit nik.lsp.manifest;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes,
  nikrun.lsp.types, nikrun.lsp.uri, nikrun.lsp.utf16, nikrun.lsp.documents;

function BuildManifestDocumentSymbols(ADoc: TLspDocument): TLspDocumentSymbolArray;

function ResolveManifestDefinitions(const AManifestPath: string; ADoc: TLspDocument;
  const APos: TLspPosition): TLspLocationArray;

function ResolveManifestHover(const AManifestPath: string; ADoc: TLspDocument;
  const APos: TLspPosition): TLspHover;

function ResolveManifestCompletions(const AManifestPath: string; ADoc: TLspDocument;
  const APos: TLspPosition; const ATriggerChar: string): TLspCompletionList;

function BuildManifestInlayHints(const ManifestPath: string; Doc: TLspDocument;
  const Range: TLspRange): TLspInlayHintArray;

implementation

uses
  nik.types, nik.platform, nik.paths, nik.fs, nik.archive,
  nik.sdk.manifest, nik.sdk.config, nik.sdk.manager, nik.pkg.types, nik.pkg.lock, nik.pkg.fetch, nik.manifest.types,
  nik.manifest.schema, nik.manifest.kind;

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

  TYamlStackEntry = record
    Indent: Integer;
    KeyName: string;
    LineIndex: Integer;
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
    Installed: TInstalledSdk;
    HasRemote: Boolean;
    Remote: TRemoteSdkEntry;
    UpdateAvailable: Boolean;
  end;
  TSdkVersionCandidateArray = array of TSdkVersionCandidate;

function IsSpaceOrTab(ACh: Char): Boolean; inline;
begin
  Result := (ACh = ' ') or (ACh = #9);
end;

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
    (ACanonicalField = 'build.resourcePaths');
end;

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
  Stack: array of TYamlStackEntry;
  StackLen, L, I, CursorByte, EffectiveIndent, ParentLineIdx, CheckIdx: Integer;
  PriorLine, CurLine: TYamlLogicalLine;
  RawCurLine: string;
  DummyQuoted: Boolean;
begin
  Result := Default(TYamlCursorContext);
  if (ADoc = nil) or (APos.Line < 0) or (APos.Line >= ADoc.LineCount) then
    Exit;

  Stack := nil;
  StackLen := 0;
  for L := 0 to APos.Line - 1 do
  begin
    PriorLine := ParseYamlLogicalLine(ADoc.GetLineText(L));
    if PriorLine.IsBlank or PriorLine.IsSeqItem then
      Continue;
    if PriorLine.HasColon and (PriorLine.KeyName <> '') then
    begin
      while (StackLen > 0) and (Stack[StackLen - 1].Indent >= PriorLine.Indent) do
        Dec(StackLen);
      SetLength(Stack, StackLen + 1);
      Stack[StackLen].Indent := PriorLine.Indent;
      Stack[StackLen].KeyName := PriorLine.KeyName;
      Stack[StackLen].LineIndex := L;
      Inc(StackLen);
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
    while (StackLen > 0) and (Stack[StackLen - 1].Indent >= EffectiveIndent) do
      Dec(StackLen);
  end
  else if CurLine.IsSeqItem and (CursorByte > CurLine.Indent) then
  begin
    EffectiveIndent := CurLine.Indent;
    while (StackLen > 0) and
          ((Stack[StackLen - 1].Indent > EffectiveIndent) or
           ((Stack[StackLen - 1].Indent = EffectiveIndent) and (not IsSequenceFieldKey(Stack[StackLen - 1].KeyName)))) do
      Dec(StackLen);
  end
  else if CursorByte <= CurLine.Indent then
  begin
    EffectiveIndent := CursorByte - 1;
    if EffectiveIndent < 0 then
      EffectiveIndent := 0;
    while (StackLen > 0) and (Stack[StackLen - 1].Indent >= EffectiveIndent) do
      Dec(StackLen);
  end
  else
  begin
    EffectiveIndent := CurLine.Indent;
    while (StackLen > 0) and (Stack[StackLen - 1].Indent >= EffectiveIndent) do
      Dec(StackLen);
  end;

  Result.ParentPath := '';
  for I := 0 to StackLen - 1 do
  begin
    if Result.ParentPath = '' then
      Result.ParentPath := Stack[I].KeyName
    else
      Result.ParentPath := Result.ParentPath + '.' + Stack[I].KeyName;
  end;
  if StackLen > 0 then
    ParentLineIdx := Stack[StackLen - 1].LineIndex
  else
    ParentLineIdx := -1;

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

function MatchesHostPlatform(const HostOs, HostCpu: string): Boolean;
begin
  if not SameText(HostOs, GetHostOs) then
    Exit(False);
  if SameText(HostCpu, GetHostCpu) then
    Exit(True);
  // Windows ARM64 can transparently run x86_64-win64 SDKs when native ARM64 is absent
  if SameText(GetHostOs, 'win64') and SameText(GetHostCpu, 'aarch64') and SameText(HostCpu, 'x86_64') then
    Exit(True);
  Result := False;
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
  InstalledList: TInstalledSdkArray;
  RemoteIdx: TSdkIndex;
  HasRemote, DummyNeedsRefresh, UpdAvail: Boolean;
  I, J, Idx: Integer;
  MatchedInst: TInstalledSdk;
  Tmp: TSdkVersionCandidate;
begin
  Result := nil;

  InstalledList := ListInstalledSdks;
  HasRemote := TryLoadCachedSdkIndex(RemoteIdx, DummyNeedsRefresh);

  // 1. Installed SDKs matching host platform
  for I := 0 to High(InstalledList) do
  begin
    if not IsExactFpcVersion(InstalledList[I].Manifest.FpcVersion) then
      Continue;
    if not MatchesHostPlatform(
         InstalledList[I].Manifest.HostOs,
         InstalledList[I].Manifest.HostCpu) then
      Continue;

    Idx := FindOrAddSdkVersionCandidate(Result, InstalledList[I].Manifest.FpcVersion);
    // Prefer exact host CPU match over ARM64->x64 fallback
    if (not Result[Idx].HasInstalled) or
       SameText(InstalledList[I].Manifest.HostCpu, GetHostCpu) then
    begin
      Result[Idx].HasInstalled := True;
      Result[Idx].Installed := InstalledList[I];
    end;
  end;

  // 2. Remote/cached index SDKs matching host platform
  if HasRemote then
  begin
    for I := 0 to High(RemoteIdx.Sdks) do
    begin
      if not IsExactFpcVersion(RemoteIdx.Sdks[I].FpcVersion) then
        Continue;
      if not MatchesHostPlatform(
           RemoteIdx.Sdks[I].HostOs,
           RemoteIdx.Sdks[I].HostCpu) then
        Continue;

      Idx := FindOrAddSdkVersionCandidate(Result, RemoteIdx.Sdks[I].FpcVersion);
      if (not Result[Idx].HasRemote) or
         (SameText(RemoteIdx.Sdks[I].HostCpu, GetHostCpu) and
          (not SameText(Result[Idx].Remote.HostCpu, GetHostCpu))) then
      begin
        Result[Idx].HasRemote := True;
        Result[Idx].Remote := RemoteIdx.Sdks[I];
        if MatchRemoteSdkInstallState(InstalledList, RemoteIdx.Sdks[I], MatchedInst, UpdAvail) then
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

function FormatSdkCandidateHoverSection(const ACand: TSdkVersionCandidate): string;
var
  SizeStr, CommitStr: string;
begin
  if ACand.HasInstalled then
  begin
    Result :=
      '**SDK Status:** Installed locally (`' + ACand.Installed.Manifest.HostTriplet + '`)' + #10 +
      '- **SDK ID:** `' + ACand.Installed.Manifest.SdkId + '`';
    if ACand.Installed.Manifest.GitCommit <> '' then
      Result := Result + #10 + '- **Compiler commit:** `' + ShortCommitStr(ACand.Installed.Manifest.GitCommit) + '`';
    Result := Result + #10 + '- **Path:** `' + NormalizeForwardSlashes(ACand.Installed.InstallPath) + '`';
    if ACand.UpdateAvailable and ACand.HasRemote then
      Result := Result + #10 + '- **Update available:** `' + ACand.Remote.SdkId + '` (run `nik sdk update ' + ACand.Version + '`)';
  end
  else if ACand.HasRemote then
  begin
    SizeStr := FormatSizeMb(ACand.Remote.SizeBytes);
    CommitStr := ShortCommitStr(ACand.Remote.GitCommit);
    Result :=
      '**SDK Status:** Available online (`' + ACand.Remote.HostTriplet + '`, not yet installed locally)' + #10 +
      '- **Remote SDK:** `' + ACand.Remote.SdkId + '`';
    if CommitStr <> '' then
      Result := Result + ' (`' + CommitStr + '`)';
    if SizeStr <> '' then
      Result := Result + ' — ' + SizeStr;
    Result := Result + #10 + '- **Provisioning:** Installed automatically on `nik build`, or via `nik sdk install ' + ACand.Version + '`.';
  end
  else
    Result :=
      '**SDK Status:** Not installed locally (`~/.nikrun/sdks/`).' + #10 +
      '- Run `nik sdk install ' + ACand.Version + '` or `nik build` to download and verify this SDK.';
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
      // Strip trailing .git or / for matching
      while (Length(TargetUrl) > 1) and (TargetUrl[Length(TargetUrl)] = '/') do
        Delete(TargetUrl, Length(TargetUrl), 1);
      if (Length(TargetUrl) > 4) and SameText(Copy(TargetUrl, Length(TargetUrl) - 3, 4), '.git') then
        Delete(TargetUrl, Length(TargetUrl) - 3, 4);

      for I := 0 to High(Lock.Packages) do
        if SameText(Lock.Packages[I].Url, TargetUrl) then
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

function HasPascalEntryExtension(const AFileName: string): Boolean;
var
  Ext: string;
begin
  Ext := LowerCase(ExtractFileExt(AFileName));
  Result := (Ext = '.pas') or (Ext = '.pp') or (Ext = '.lpr') or (Ext = '.dpr');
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
                  if ((SubRec.Attr and faDirectory) = 0) and HasPascalEntryExtension(SubRec.Name) then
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
          if AIncludePascalFiles and HasPascalEntryExtension(Rec.Name) then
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
        'Named profile overlay selectable via `nik build -p ' + Ctx.TokenText + '` or `Nikrun: Select Active Profile` in `nikrun.vscode`.';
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
        if FileExists(ResolvedPath) or DirectoryExists(ResolvedPath) then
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
    while (Length(TargetUrl) > 1) and (TargetUrl[Length(TargetUrl)] = '/') do
      Delete(TargetUrl, Length(TargetUrl), 1);
    if (Length(TargetUrl) > 4) and SameText(Copy(TargetUrl, Length(TargetUrl) - 3, 4), '.git') then
      Delete(TargetUrl, Length(TargetUrl) - 3, 4);

    try
      Lock := LoadLockFile(ProjDir);
      if Lock.ExistsOnDisk then
        for I := 0 to High(Lock.Packages) do
          if SameText(Lock.Packages[I].Url, TargetUrl) then
          begin
            CacheDir := '';
            if (Lock.Packages[I].Kind = lpkGit) and (Lock.Packages[I].Rev <> '') then
              FindCachedGitPackageDir(Lock.Packages[I].Url, Lock.Packages[I].Rev, DummyCommit, CacheDir, DummyIntegrity)
            else if (Lock.Packages[I].Kind = lpkArchive) and (Lock.Packages[I].Sha256 <> '') then
              FindCachedArchiveDir(Lock.Packages[I].Sha256, CacheDir);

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

function BuildManifestInlayHints(const ManifestPath: string; Doc: TLspDocument;
  const Range: TLspRange): TLspInlayHintArray;
var
  Stack: array of TYamlStackEntry;
  StackCount, L, I, HintCount: Integer;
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
  Stack := nil;
  StackCount := 0;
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

    while (StackCount > 0) and (Stack[StackCount - 1].Indent >= Parsed.Indent) do
      Dec(StackCount);

    ParentPath := '';
    for I := 0 to StackCount - 1 do
    begin
      if ParentPath <> '' then
        ParentPath := ParentPath + '.';
      ParentPath := ParentPath + Stack[I].KeyName;
    end;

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
          while (Length(TargetUrl) > 1) and (TargetUrl[Length(TargetUrl)] = '/') do
            Delete(TargetUrl, Length(TargetUrl), 1);
          if (Length(TargetUrl) > 4) and SameText(Copy(TargetUrl, Length(TargetUrl) - 3, 4), '.git') then
            Delete(TargetUrl, Length(TargetUrl) - 3, 4);

          if TargetUrl <> '' then
          begin
            EnsureLockLoaded;
            FoundLock := False;
            if Lock.ExistsOnDisk then
            begin
              for I := 0 to High(Lock.Packages) do
              begin
                if SameText(Lock.Packages[I].Url, TargetUrl) then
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
      SetLength(Stack, StackCount + 1);
      Stack[StackCount].Indent := Parsed.Indent;
      Stack[StackCount].KeyName := Parsed.KeyName;
      Stack[StackCount].LineIndex := L;
      Inc(StackCount);
    end;
  end;
end;

end.
