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
  nik.manifest.resolve, nik.manifest.schema, nik.manifest.kind, nik.yaml, nik.yaml.lexer, nik.lsp.yamlstack,
  nik.paths.patterns;

type
  TYamlCursorRole = (
    ycrNone,
    ycrKey,
    ycrScalarValue,
    ycrSeqItem
  );

  { One line of the document as the YAML tokenizer reads it. }
  TManifestLine = record
    Text: string;
    Tokens: TYamlLineTokens;
    KeyName: string; // decoded, '' when the line has no key
    { 'key:' or 'key: value', not the first entry of a list item ('- key: value'). }
    function IsEntry: Boolean;
    { The decoded value; '' when there is none, when it is a flow collection or when it is invalid. }
    function ScalarValue: string;
    { What the cursor can name before the colon: the key, or all of a line that has no colon yet. }
    function KeyOrContent: TYamlSpan;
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
    TokenText: string;        // Decoded token at cursor
    TokenQuoting: TYamlQuoting; // Whether the cursor is inside '...' or "..."
    TokenIsInvalid: Boolean;  // The token is no value nik would read (open quotes, an unknown escape)
    TokenInFlow: Boolean;     // The token is an item of [a, b]
    HasColonOnLine: Boolean;  // True if key line already has ':'
    IsFirstListElement: Boolean;
    TriggeredRightAfterDelim: Boolean; // True right after ': ', '- ', or ', '
    TokenRange: TLspRange;    // The token without its quotes: what a hover shows and a completion replaces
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

{ TManifestLine }

function TManifestLine.IsEntry: Boolean;
begin
  Result := (KeyName <> '') and not Tokens.IsSequenceItem;
end;

function TManifestLine.ScalarValue: string;
var
  Scalar: TYamlScalar;
begin
  Result := '';
  if Tokens.Value.IsEmpty or IsYamlFlowCollection(Text, Tokens.Value) then
    Exit;
  Scalar := DecodeYamlScalar(Text, Tokens.Value);
  if not Scalar.Problem.Found then
    Result := Scalar.Text;
end;

function TManifestLine.KeyOrContent: TYamlSpan;
begin
  if Tokens.ColonByte > 0 then
    Result := Tokens.Key
  else
    Result := Tokens.Content;
end;

function ReadManifestLine(Doc: TLspDocument; LineNo: Integer): TManifestLine;
begin
  Result.Text := Doc.GetLineText(LineNo);
  Result.Tokens := TokenizeYamlLine(Result.Text);
  Result.KeyName := '';
  if Result.Tokens.HasKey then
    Result.KeyName := DecodeYamlScalar(Result.Text, Result.Tokens.Key).Text;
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

{ The range of Span on line LineNo. }
function MakeSpanRange(LineNo: Integer; const LineUtf8: string; const Span: TYamlSpan): TLspRange;
begin
  Result := MakeLineRange(LineNo, LineUtf8, Span.First, Span.Last + 1);
end;

{ Makes the scalar Raw the token at the cursor; an empty one is a place to insert at CursorByte. }
procedure SetCursorToken(var Ctx: TYamlCursorContext; LineNo: Integer; const LineUtf8: string;
  const Raw: TYamlSpan; CursorByte: Integer);
var
  Scalar: TYamlScalar;
begin
  Scalar := DecodeYamlScalar(LineUtf8, Raw);
  Ctx.TokenText := Scalar.Text;
  Ctx.TokenQuoting := Scalar.Quoting;
  Ctx.TokenIsInvalid := Scalar.Problem.Found;
  if (Scalar.Quoting = yqNone) and (Scalar.Text = '') then
    Ctx.TokenRange := MakeLineRange(LineNo, LineUtf8, CursorByte, CursorByte)
  else
    Ctx.TokenRange := MakeSpanRange(LineNo, LineUtf8, Scalar.Source);
end;

{ Makes the item at the cursor the token when the cursor is between the brackets of the flow list Value. }
function TrySetFlowListToken(var Ctx: TYamlCursorContext; LineNo: Integer; const LineUtf8: string;
  const Value: TYamlSpan; CursorByte: Integer): Boolean;
var
  Flow: TYamlFlowTokens;
  Index, Before: Integer;
begin
  Result := False;
  if Value.IsEmpty or (LineUtf8[Value.First] <> '[') or (CursorByte <= Value.First) then
    Exit;
  Flow := TokenizeYamlFlow(LineUtf8, Value);
  if (Flow.CloseByte > 0) and (CursorByte > Flow.CloseByte) then
    Exit;

  Index := 0;
  while (Index < High(Flow.Parts)) and (CursorByte > Flow.Parts[Index].Last + 1) do
    Inc(Index);
  Ctx.TokenInFlow := True;
  Ctx.IsFirstListElement := Index = 0;
  Before := CursorByte - 1;
  while (Before >= Flow.Parts[Index].First) and IsSpaceOrTab(LineUtf8[Before]) do
    Dec(Before);
  Ctx.TriggeredRightAfterDelim := (Index > 0) and (Before < Flow.Parts[Index].First);
  SetCursorToken(Ctx, LineNo, LineUtf8, Flow.Parts[Index], CursorByte);
  Result := True;
end;

procedure CollectSiblingKeysInMapping(ADoc: TLspDocument; AParentLine, ACursorLine, ATargetIndent: Integer;
  out AKeys: TStringArray);
var
  StartLine, L, Count, I: Integer;
  Parsed: TManifestLine;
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
    Parsed := ReadManifestLine(ADoc, L);
    if Parsed.Tokens.IsBlank then
      Continue;
    if (AParentLine >= 0) and (Parsed.Tokens.Indent < ATargetIndent) then
      Break;
    if (Parsed.Tokens.Indent = ATargetIndent) and Parsed.IsEntry then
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
  PriorLine, CurLine: TManifestLine;
  RawCurLine: string;
begin
  Result := Default(TYamlCursorContext);
  if (ADoc = nil) or (APos.Line < 0) or (APos.Line >= ADoc.LineCount) then
    Exit;

  Stack.Clear;
  for L := 0 to APos.Line - 1 do
  begin
    PriorLine := ReadManifestLine(ADoc, L);
    if PriorLine.IsEntry then
    begin
      Stack.CloseForKey(PriorLine.Tokens.Indent);
      Stack.Push(PriorLine.Tokens.Indent, PriorLine.KeyName, L);
    end;
  end;

  CurLine := ReadManifestLine(ADoc, APos.Line);
  RawCurLine := CurLine.Text;
  CursorByte := Utf16ColToByteIndex(RawCurLine, APos.Character);

  if (CurLine.Tokens.CommentStart > 0) and (CursorByte > CurLine.Tokens.CommentStart) then
  begin
    Result.InComment := True;
    Exit;
  end;

  if CurLine.Tokens.IsBlank then
  begin
    EffectiveIndent := CursorByte - 1;
    if EffectiveIndent < 0 then
      EffectiveIndent := 0;
    Stack.CloseForKey(EffectiveIndent);
  end
  else if CurLine.Tokens.IsSequenceItem and (CursorByte > CurLine.Tokens.Indent) then
  begin
    EffectiveIndent := CurLine.Tokens.Indent;
    Stack.CloseForSeqItem(EffectiveIndent, @IsSequenceFieldKey);
  end
  else if CursorByte <= CurLine.Tokens.Indent then
  begin
    EffectiveIndent := CursorByte - 1;
    if EffectiveIndent < 0 then
      EffectiveIndent := 0;
    Stack.CloseForKey(EffectiveIndent);
  end
  else
  begin
    EffectiveIndent := CurLine.Tokens.Indent;
    Stack.CloseForKey(EffectiveIndent);
  end;

  Result.ParentPath := Stack.Path;
  ParentLineIdx := Stack.ParentLine;

  ClassifyManifestScope(Result.ParentPath, Result.RootArtifact, Result.CanonicalParent, Result.IsOverlay);
  if Result.CanonicalParent = '' then
    Exit;

  Result.Valid := True;

  if CurLine.Tokens.IsSequenceItem and (CursorByte > CurLine.Tokens.Indent) then
  begin
    Result.Role := ycrSeqItem;
    Result.CanonicalField := MakeCanonicalField(Result.CanonicalParent, '');

    Result.IsFirstListElement := True;
    if ParentLineIdx >= 0 then
      for L := ParentLineIdx + 1 to APos.Line - 1 do
      begin
        if ReadManifestLine(ADoc, L).Tokens.IsSequenceItem then
        begin
          Result.IsFirstListElement := False;
          Break;
        end;
      end;

    CheckIdx := CursorByte - 1;
    while (CheckIdx > CurLine.Tokens.Content.First) and IsSpaceOrTab(RawCurLine[CheckIdx]) do
      Dec(CheckIdx);
    Result.TriggeredRightAfterDelim := (CheckIdx = CurLine.Tokens.Content.First) and (CursorByte > CurLine.Tokens.Content.First + 1);

    SetCursorToken(Result, APos.Line, RawCurLine, CurLine.Tokens.Item, CursorByte);
    Exit;
  end;

  if (not CurLine.Tokens.IsBlank) and (CursorByte > CurLine.Tokens.Indent) and (CurLine.Tokens.ColonByte > 0) then
  begin
    Result.CurrentKey := CurLine.KeyName;
    Result.HasColonOnLine := True;
    Result.InlineScalarValue := CurLine.ScalarValue;

    if CursorByte <= CurLine.Tokens.ColonByte then
    begin
      Result.Role := ycrKey;
      Result.CanonicalField := MakeCanonicalField(Result.CanonicalParent, Result.CurrentKey);
      SetCursorToken(Result, APos.Line, RawCurLine, CurLine.Tokens.Key, CursorByte);
      CollectSiblingKeysInMapping(ADoc, ParentLineIdx, APos.Line, EffectiveIndent, Result.ExistingKeys);
    end
    else
    begin
      Result.CanonicalField := MakeCanonicalField(Result.CanonicalParent, Result.CurrentKey);
      if TrySetFlowListToken(Result, APos.Line, RawCurLine, CurLine.Tokens.Value, CursorByte) then
      begin
        Result.Role := ycrSeqItem;
        Exit;
      end;

      if IsMappingOnlyScopeAndKey(Result.CanonicalParent, Result.CurrentKey) or
         IsYamlFlowCollection(RawCurLine, CurLine.Tokens.Value) then
      begin
        Result.Role := ycrNone;
        Exit;
      end;

      Result.Role := ycrScalarValue;
      Result.IsFirstListElement := True; // a single value is a list of one item
      CheckIdx := CursorByte - 1;
      while (CheckIdx > CurLine.Tokens.ColonByte) and IsSpaceOrTab(RawCurLine[CheckIdx]) do
        Dec(CheckIdx);
      Result.TriggeredRightAfterDelim := (CheckIdx = CurLine.Tokens.ColonByte) and (CursorByte > CurLine.Tokens.ColonByte + 1);

      SetCursorToken(Result, APos.Line, RawCurLine, CurLine.Tokens.Value, CursorByte);
    end;
    Exit;
  end;

  if IsSequenceScope(Result.CanonicalParent) then
  begin
    Result.Valid := False;
    Exit;
  end;

  Result.Role := ycrKey;
  Result.CanonicalField := Result.CanonicalParent;
  if CurLine.Tokens.IsBlank or (CursorByte <= CurLine.Tokens.Indent) then
    SetCursorToken(Result, APos.Line, RawCurLine, TYamlSpan.Create(CursorByte, CursorByte - 1), CursorByte)
  else
  begin
    SetCursorToken(Result, APos.Line, RawCurLine, CurLine.KeyOrContent, CursorByte);
    Result.CurrentKey := Result.TokenText;
    Result.CanonicalField := MakeCanonicalField(Result.CanonicalParent, Result.CurrentKey);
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

// The url and path of a dependency written as a flow mapping: '{path: ../lib}'.
procedure ReadFlowDependencySource(const Line: TManifestLine; out Url, Path: string);
var
  Flow: TYamlFlowTokens;
  Part, Key, Value: TYamlSpan;
  I, ColonByte: Integer;
  KeyName: string;
begin
  Url := '';
  Path := '';
  Flow := TokenizeYamlFlow(Line.Text, Line.Tokens.Value);
  for I := 0 to High(Flow.Parts) do
  begin
    Part := Flow.Parts[I].Trimmed(Line.Text);
    if Part.IsEmpty or not SplitYamlKeyValue(Line.Text, Part, True, ColonByte, Key, Value) then
      Continue;
    KeyName := DecodeYamlScalar(Line.Text, Key).Text;
    if KeyName = 'url' then
      Url := DecodeYamlScalar(Line.Text, Value).Text
    else if KeyName = 'path' then
      Path := DecodeYamlScalar(Line.Text, Value).Text;
  end;
end;

{ Where the dependency declared on line KeyLine comes from: its URL without the version, or its local path;
  both are '' when the line and the lines below it name neither. }
procedure ReadDependencySource(Doc: TLspDocument; KeyLine: Integer; out Url, Path: string);
var
  Key, Line: TManifestLine;
  L: Integer;
begin
  Url := '';
  Path := '';
  Key := ReadManifestLine(Doc, KeyLine);
  if IsYamlFlowCollection(Key.Text, Key.Tokens.Value) then
  begin
    ReadFlowDependencySource(Key, Url, Path);
    Exit;
  end;
  if not Key.Tokens.Value.IsEmpty then
  begin
    if Pos('://', Key.ScalarValue) > 0 then
      Url := ExtractUrlBaseBeforeAt(Key.ScalarValue)
    else
      Path := Key.ScalarValue;
    Exit;
  end;
  for L := KeyLine + 1 to Doc.LineCount - 1 do
  begin
    Line := ReadManifestLine(Doc, L);
    if Line.Tokens.IsBlank then
      Continue;
    if Line.Tokens.Indent <= Key.Tokens.Indent then
      Break;
    if Line.IsEntry and (Line.KeyName = 'url') then
      Url := Line.ScalarValue
    else if Line.IsEntry and (Line.KeyName = 'path') then
      Path := Line.ScalarValue;
  end;
end;

function DescribeDependencyLockStatus(const AManifestPath: string; ADoc: TLspDocument; AKeyLine: Integer): string;
var
  ProjDir, TargetUrl, TargetPath, ResolvedLocal: string;
  Lock: TLockFile;
  I: Integer;
begin
  Result := '';
  if AManifestPath = '' then
    Exit;
  ProjDir := ExtractFileDir(AManifestPath);
  if ProjDir = '' then
    Exit;

  ReadDependencySource(ADoc, AKeyLine, TargetUrl, TargetPath);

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

{ Makes Value what Item writes at the cursor: escaped for the quotes around it, quoted when it is no plain
  value. The client filters by the text it finds there, so the filter is escaped the same way. }
procedure SetCompletionValue(var Item: TLspCompletionItem; const Ctx: TYamlCursorContext; const Value: string);
begin
  Item.HasTextEdit := True;
  if Ctx.TokenQuoting = yqNone then
  begin
    Item.FilterText := Value;
    Item.TextEdit := TLspTextEdit.Create(Ctx.TokenRange, YamlScalar(Value, False, Ctx.TokenInFlow));
  end
  else
  begin
    Item.FilterText := YamlEscape(Value, Ctx.TokenQuoting);
    Item.TextEdit := TLspTextEdit.Create(Ctx.TokenRange, Item.FilterText);
  end;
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
    SetCompletionValue(Item, ACtx, ARelPath);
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
      DynamicExtra := DescribeDependencyLockStatus(AManifestPath, ADoc, APos.Line);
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

  if ((Ctx.Role = ycrScalarValue) or (Ctx.Role = ycrSeqItem)) and not Ctx.TokenIsInvalid then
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
      DynamicExtra := DescribeDependencyLockStatus(AManifestPath, ADoc, APos.Line);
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
  if (not Ctx.Valid) or Ctx.InComment or (Ctx.TokenText = '') or Ctx.TokenIsInvalid then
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

      if Ctx.HasColonOnLine or (Ctx.TokenQuoting <> yqNone) then
        NewVal := KeySpecs[I].Name
      else if KeySpecs[I].ValueKind = mvkScalar then
        NewVal := KeySpecs[I].Name + ': '
      else
        NewVal := KeySpecs[I].Name + ':';

      Item.HasTextEdit := True;
      Item.TextEdit := TLspTextEdit.Create(Ctx.TokenRange, NewVal);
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
        Item.TextEdit := TLspTextEdit.Create(Ctx.TokenRange, SdkCands[I].Version);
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
        if Ctx.TokenQuoting <> yqNone then
          NewVal := '$reset'
        else
          NewVal := '"$reset"';
        Item.HasTextEdit := True;
        Item.TextEdit := TLspTextEdit.Create(Ctx.TokenRange, NewVal);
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

        if (EnumSpecs[I].Value = '$reset') and (Ctx.TokenQuoting = yqNone) then
          NewVal := '"$reset"'
        else
          NewVal := EnumSpecs[I].Value;

        Item.HasTextEdit := True;
        Item.TextEdit := TLspTextEdit.Create(Ctx.TokenRange, NewVal);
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
  Parsed: TManifestLine;
  Scalar: TYamlScalar;
  Sym: TLspDocumentSymbol;
begin
  Result := nil;
  if (ADoc = nil) or (ADoc.LineCount <= 0) then
    Exit;

  Frames := nil;
  FrameCount := 0;
  SymCount := 0;

  for L := 0 to ADoc.LineCount - 1 do
  begin
    Parsed := ReadManifestLine(ADoc, L);
    if not Parsed.IsEntry then
      Continue;

    while (FrameCount > 0) and (Frames[FrameCount - 1].Indent >= Parsed.Tokens.Indent) do
      Dec(FrameCount);

    Sym := Default(TLspDocumentSymbol);
    if FrameCount > 0 then
      Sym.ParentIndex := Frames[FrameCount - 1].SymbolIdx
    else
      Sym.ParentIndex := -1;

    Sym.Name := Parsed.KeyName;
    if IsYamlFlowCollection(Parsed.Text, Parsed.Tokens.Value) then
    begin
      Sym.Detail := Parsed.Tokens.Value.TextIn(Parsed.Text);
      if Sym.Detail[1] = '[' then
        Sym.Kind := lskArray
      else
        Sym.Kind := lskProperty;
    end
    else if not Parsed.Tokens.Value.IsEmpty then
    begin
      Scalar := DecodeYamlScalar(Parsed.Text, Parsed.Tokens.Value);
      Sym.Detail := Scalar.Text;
      if (Scalar.Quoting = yqNone) and (SameText(Scalar.Text, 'true') or SameText(Scalar.Text, 'false')) then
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

    Sym.SelectionRange := MakeSpanRange(L, Parsed.Text, Parsed.Tokens.Key);
    Sym.Range := MakeSpanRange(L, Parsed.Text, Parsed.Tokens.Content);

    SetLength(Result, SymCount + 1);
    Result[SymCount] := Sym;

    for I := 0 to FrameCount - 1 do
      Result[Frames[I].SymbolIdx].Range.EndPos := Sym.Range.EndPos;

    SetLength(Frames, FrameCount + 1);
    Frames[FrameCount].Indent := Parsed.Tokens.Indent;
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
  ParentPath, RootArt, CanonParent, CanonField, ScalarVal: string;
  TargetUrl, TargetPath, ResolvedLocal, LabelStr, TooltipStr, ProjDir: string;
  Parsed: TManifestLine;
  IsOverlay, SdksLoaded, LockLoaded, FoundLock: Boolean;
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
    Parsed := ReadManifestLine(Doc, L);
    if not Parsed.IsEntry then
      Continue;

    Stack.CloseForKey(Parsed.Tokens.Indent);

    ParentPath := Stack.Path;

    ClassifyManifestScope(ParentPath, RootArt, CanonParent, IsOverlay);
    CanonField := MakeCanonicalField(CanonParent, Parsed.KeyName);

    if (L >= Range.StartPos.Line) and (L <= Range.EndPos.Line) and (not Parsed.Tokens.Value.IsEmpty) then
    begin
      ScalarVal := Parsed.ScalarValue;
      HintPos := TLspPosition.Create(L, ByteIndexToUtf16Col(Parsed.Text, Parsed.Tokens.Content.Last + 1));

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
        ReadDependencySource(Doc, L, TargetUrl, TargetPath);
        if TargetUrl <> '' then
        begin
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
        else if (TargetPath <> '') and (ProjDir <> '') and
                ((CanonParent = 'dependencies') or (Parsed.KeyName = 'path')) then
        begin
          ResolvedLocal := ResolveRelativePath(ProjDir, TargetPath);
          if DirectoryExists(ResolvedLocal) or FileExists(ResolvedLocal) then
            EmitHint(HintPos, 'local', 'Local path: `' + NormalizeForwardSlashes(ResolvedLocal) + '`')
          else
            EmitHint(HintPos, 'missing on disk', 'Missing local path: `' + NormalizeForwardSlashes(ResolvedLocal) + '`');
        end;
      end;
    end;

    // Push container key onto stack when it has no inline value (or mapping header)
    if Parsed.Tokens.Value.IsEmpty then
    begin
      Stack.Push(Parsed.Tokens.Indent, Parsed.KeyName, L);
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

{$push}{$warn 6018 off}
function BuildManifestPathDiagnostics(const ManifestPath: string; Doc: TLspDocument;
  const Parsed: TParsedManifest; const ProfileName: string): TLspDiagnosticArray;
var
  ProjDir, EffProfile, ParentPath, RootArt, CanonParent, CanonField: string;
  MainTarget, TestTarget: TPlatform;
  Stack: TYamlParentStack;
  L, I, DiagCount: Integer;
  LineInfo: TManifestLine;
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

  procedure CheckRawItemSlice(LineNo: Integer; const LineUtf8: string; const Raw: TYamlSpan;
    const BaseDir, FieldLabel: string);
  var
    Scalar: TYamlScalar;
    Decoded: string;
    Check: TSearchDirectoryCheck;
    Diag: TLspDiagnostic;
  begin
    Scalar := DecodeYamlScalar(LineUtf8, Raw);
    Decoded := Scalar.Text;
    if (Trim(Decoded) = '') or SameText(Trim(Decoded), '$reset') then
      Exit;

    if IsSearchPathPattern(Decoded) then
    begin
      if Length(MatchSearchPathPattern(BaseDir, Decoded)) > 0 then
        Exit;
      Diag := Default(TLspDiagnostic);
      Diag.Range := MakeSpanRange(LineNo, LineUtf8, Scalar.Source);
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
      Diag.Range := MakeSpanRange(LineNo, LineUtf8,
        Scalar.SourceSpan(Check.SegmentStartByte, Check.SegmentEndByte))
    else
      Diag.Range := MakeSpanRange(LineNo, LineUtf8, Scalar.Source);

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

  procedure CheckFlowSequenceValue(LineNo: Integer; const LineUtf8: string; const Value: TYamlSpan;
    const BaseDir, FieldLabel: string);
  var
    Parts: TYamlSpanArray;
    K: Integer;
  begin
    if Value.IsEmpty or (LineUtf8[Value.First] <> '[') then
      Exit;
    Parts := TokenizeYamlFlow(LineUtf8, Value).Parts;
    for K := 0 to High(Parts) do
      CheckRawItemSlice(LineNo, LineUtf8, Parts[K], BaseDir, FieldLabel);
  end;

var
  BaseDir, FieldLabel, SubKey: string;
  MapEntries: TYamlSpanArray;
  MapKey, MapValue: TYamlSpan;
  K, ColonByte: Integer;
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
    LineInfo := ReadManifestLine(Doc, L);
    if LineInfo.Tokens.IsSequenceItem then
    begin
      Stack.CloseForSeqItem(LineInfo.Tokens.Indent, @IsSequenceFieldKey);

      if LineInfo.Tokens.Item.IsEmpty then
        Continue;

      ParentPath := Stack.Path;

      ClassifyManifestScope(ParentPath, RootArt, CanonParent, IsOverlay);
      if (RootArt = '') or (RootArt = 'template') or (CanonParent = '') then
        Continue;

      SplitDotSegments(ParentPath, PathSegs);
      if (not ResolveOverlayContext(PathSegs, Overlay, OverlayActive)) or (not OverlayActive) then
        Continue;

      if ResolveFieldTarget(CanonParent, '', PathSegs, Overlay, BaseDir, FieldLabel) then
        CheckRawItemSlice(L, LineInfo.Text, LineInfo.Tokens.Item, BaseDir, FieldLabel);
      Continue;
    end;

    if not LineInfo.IsEntry then
      Continue;

    Stack.CloseForKey(LineInfo.Tokens.Indent);

    ParentPath := Stack.Path;

    ClassifyManifestScope(ParentPath, RootArt, CanonParent, IsOverlay);
    CanonField := MakeCanonicalField(CanonParent, LineInfo.KeyName);

    if (not LineInfo.Tokens.Value.IsEmpty) and (RootArt <> '') and (RootArt <> 'template') then
    begin
      SplitDotSegments(ParentPath, PathSegs);
      if ResolveOverlayContext(PathSegs, Overlay, OverlayActive) and OverlayActive then
      begin
        if (LineInfo.Text[LineInfo.Tokens.Value.First] = '[') and
           ResolveFieldTarget(CanonField, '', PathSegs, Overlay, BaseDir, FieldLabel) then
          CheckFlowSequenceValue(L, LineInfo.Text, LineInfo.Tokens.Value, BaseDir, FieldLabel)
        else if (CanonParent = 'dependencies') and (LineInfo.Text[LineInfo.Tokens.Value.First] = '{') then
        begin
          MapEntries := TokenizeYamlFlow(LineInfo.Text, LineInfo.Tokens.Value).Parts;
          for K := 0 to High(MapEntries) do
          begin
            if not SplitYamlKeyValue(LineInfo.Text, MapEntries[K], True, ColonByte, MapKey, MapValue) then
              Continue;
            SubKey := DecodeYamlScalar(LineInfo.Text, MapKey).Text;
            if ((SubKey = 'unitPaths') or (SubKey = 'includePaths') or (SubKey = 'excludePaths')) and
               ResolveFieldTarget('depMapping.' + SubKey, LineInfo.KeyName, PathSegs, Overlay,
                 BaseDir, FieldLabel) then
              CheckFlowSequenceValue(L, LineInfo.Text, MapValue, BaseDir, FieldLabel);
          end;
        end;
      end;
    end;

    if LineInfo.Tokens.Value.IsEmpty then
    begin
      Stack.Push(LineInfo.Tokens.Indent, LineInfo.KeyName, L);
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
function CollectListItems(Doc: TLspDocument; KeyLine: Integer; const Key: TManifestLine): TListItemArray;
var
  Items: TListItemArray;
  Line: TManifestLine;
  Flow: TYamlFlowTokens;
  K, L: Integer;

  procedure Add(LineNo: Integer; const LineUtf8: string; const Raw: TYamlSpan);
  var
    N: Integer;
  begin
    N := Length(Items);
    SetLength(Items, N + 1);
    Items[N].Text := DecodeYamlScalar(LineUtf8, Raw).Text;
    Items[N].Line := LineNo;
    Items[N].EndByte := Raw.Trimmed(LineUtf8).Last;
  end;

begin
  Items := nil;
  if not Key.Tokens.Value.IsEmpty then
  begin
    if Key.Text[Key.Tokens.Value.First] = '[' then
    begin
      Flow := TokenizeYamlFlow(Key.Text, Key.Tokens.Value);
      if not Flow.Problem.Found then
        for K := 0 to High(Flow.Parts) do
          if not Flow.Parts[K].Trimmed(Key.Text).IsEmpty then
            Add(KeyLine, Key.Text, Flow.Parts[K]);
    end;
    Exit(Items);
  end;
  for L := KeyLine + 1 to Doc.LineCount - 1 do
  begin
    Line := ReadManifestLine(Doc, L);
    if Line.Tokens.IsBlank then
      Continue;
    if (not Line.Tokens.IsSequenceItem) or (Line.Tokens.Indent < Key.Tokens.Indent) then
      Break;
    if not Line.Tokens.Item.IsEmpty then
      Add(L, Line.Text, Line.Tokens.Item);
  end;
  Result := Items;
end;

{ The items of the sibling key SiblingName of the key on line KeyLine (same mapping, same indent). }
function CollectSiblingListItems(Doc: TLspDocument; KeyLine, KeyIndent: Integer;
  const SiblingName: string): TListItemArray;
var
  L, First: Integer;
  Info: TManifestLine;
begin
  Result := nil;
  First := 0;
  for L := KeyLine - 1 downto 0 do
  begin
    Info := ReadManifestLine(Doc, L);
    if (not Info.Tokens.IsBlank) and (not Info.Tokens.IsSequenceItem) and (Info.Tokens.Indent < KeyIndent) then
    begin
      First := L + 1;
      Break;
    end;
  end;
  for L := First to Doc.LineCount - 1 do
  begin
    Info := ReadManifestLine(Doc, L);
    if Info.Tokens.IsBlank or Info.Tokens.IsSequenceItem then
      Continue;
    if Info.Tokens.Indent < KeyIndent then
      Break;
    if (Info.Tokens.Indent = KeyIndent) and (Info.KeyName = SiblingName) then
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
  Item, Key: TManifestLine;
begin
  // A flow list sits on its key line; a block item belongs to the nearest key above at its indent or less
  KeyLine := ItemLine;
  Item := ReadManifestLine(Doc, ItemLine);
  if Item.Tokens.IsSequenceItem then
    for L := ItemLine - 1 downto 0 do
    begin
      Key := ReadManifestLine(Doc, L);
      if (not Key.Tokens.IsBlank) and (not Key.Tokens.IsSequenceItem) and (Key.Tokens.Indent <= Item.Tokens.Indent) then
      begin
        KeyLine := L;
        Break;
      end;
    end;
  Key := ReadManifestLine(Doc, KeyLine);
  Result := ItemTexts(CollectSiblingListItems(Doc, KeyLine, Key.Tokens.Indent, 'excludePaths'));
end;

function BuildManifestPatternHints(const ManifestPath: string; Doc: TLspDocument;
  const Range: TLspRange): TLspInlayHintArray;
const
  PathListKeys: array[0..4] of string = ('unitPaths', 'includePaths', 'libraryPaths', 'objectPaths',
    'resourcePaths');
var
  ProjDir, RootArt, CanonParent, CanonField: string;
  Stack: TYamlParentStack;
  Parsed: TManifestLine;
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
    Parsed := ReadManifestLine(Doc, L);
    if Parsed.Tokens.IsBlank then
      Continue;
    if Parsed.Tokens.IsSequenceItem then
    begin
      Stack.CloseForSeqItem(Parsed.Tokens.Indent, @IsSequenceFieldKey);
      Continue;
    end;
    if not Parsed.IsEntry then
      Continue;
    Stack.CloseForKey(Parsed.Tokens.Indent);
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
        Items := CollectSiblingListItems(Doc, L, Parsed.Tokens.Indent, PathListKeys[J]);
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
      ExcludeEntries := ItemTexts(CollectSiblingListItems(Doc, L, Parsed.Tokens.Indent, 'excludePaths'));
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
        EmitHint(L, Parsed.Tokens.Content.Last, '= ' + FolderCountText(Length(Exp.Paths)),
          FormatFolderList('The search directories of this list, after `excludePaths`:', Exp.Paths));
      end;
    end;
    if Parsed.Tokens.Value.IsEmpty then
      Stack.Push(Parsed.Tokens.Indent, Parsed.KeyName, L);
  end;
end;

end.
