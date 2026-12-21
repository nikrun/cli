unit nik.test.coverage;

{ Source-level Free Pascal & Object Pascal code coverage engine for 'nik test --coverage':
  discovers coverable project units, instruments copies in the isolated cli-test-cov overlay
  directory using Lazarus CodeTools (preserving exact 1-based line numbers and respecting active
  target/profile conditional compilation defines), parses the runner's raw hit report, and emits
  terminal summaries, JSON/NDJSON coverage objects, and LCOV tracefiles. }

interface

uses
  SysUtils, Classes, fpjson,
  nik.types, nik.platform, nik.sdk.component.compiler, nik.cache, nik.manifest.types,
  nik.compiler.diag, nik.project;

type
  TCoverageCountPair = record
    Covered: Integer;
    Total: Integer;
  end;

  TCoverageBranchInfo = record
    ProbeId: Integer;
    ImplicitElseOfStmtProbeId: Integer;
    LabelText: string;
    Line: Integer;
    Column: Integer;
    EndLine: Integer;
    EndColumn: Integer;
    Count: Int64;
  end;
  TCoverageBranchInfoArray = array of TCoverageBranchInfo;

  TCoverageStatementInfo = record
    ProbeId: Integer;
    Line: Integer;
    Column: Integer;
    EndLine: Integer;
    EndColumn: Integer;
    Count: Int64;
    Branches: TCoverageBranchInfoArray;
  end;
  TCoverageStatementInfoArray = array of TCoverageStatementInfo;

  TCoverageDeclarationInfo = record
    ProbeId: Integer;
    Name: string;
    Line: Integer;
    Column: Integer;
    EndLine: Integer;
    EndColumn: Integer;
    Count: Int64;
  end;
  TCoverageDeclarationInfoArray = array of TCoverageDeclarationInfo;

  TCoveragePerTestPair = record
    Index: Integer;
    Count: Int64;
  end;
  TCoveragePerTestPairArray = array of TCoveragePerTestPair;

  TCoveragePerTestBranchTriple = record
    StmtIndex: Integer;
    BranchIndex: Integer;
    Count: Int64;
  end;
  TCoveragePerTestBranchTripleArray = array of TCoveragePerTestBranchTriple;

  TCoveragePerTestFileEntry = record
    TestId: string;
    Statements: TCoveragePerTestPairArray;
    Declarations: TCoveragePerTestPairArray;
    Branches: TCoveragePerTestBranchTripleArray;
  end;
  TCoveragePerTestFileEntryArray = array of TCoveragePerTestFileEntry;

  TCoverageFileReport = record
    FilePath: string;
    UnitName: string;
    OverlayPath: string;
    StatementsCount: TCoverageCountPair;
    BranchesCount: TCoverageCountPair;
    DeclarationsCount: TCoverageCountPair;
    Statements: TCoverageStatementInfoArray;
    Declarations: TCoverageDeclarationInfoArray;
    PerTest: TCoveragePerTestFileEntryArray;
  end;
  TCoverageFileReportArray = array of TCoverageFileReport;

  TCoverageSession = record
    Enabled: Boolean;
    TotalProbeCount: Integer;
    OverlayDirs: TStringArray;
    ExtraIncludeDirs: TStringArray;
    Files: TCoverageFileReportArray;
    StatementsCount: TCoverageCountPair;
    BranchesCount: TCoverageCountPair;
    DeclarationsCount: TCoverageCountPair;
    LcovPath: string;
  end;

{ True for test support units (*_testkit.pas, *.testkit.pas, *_testkit.pp, *.testkit.pp). }
function IsTestSupportUnitFileName(const FileName: string): Boolean;

{ Discovers non-test, non-testkit Pascal unit candidates inside the project's base unit roots. }
function DiscoverCoverableUnitFiles(const ProjectDir, BaseEntry: string;
  const BaseUnitPaths: TStringArray): TStringArray;

{ Instruments a single Pascal unit source in memory using CodeTools (with optional active defines)
  and appends its statements, branches and declarations to FileReport, advancing NextProbeId.
  Line count is preserved 1:1. Modified is False when the file is not a unit or has 0 probes. }
procedure InstrumentPascalUnitSource(const FilePath, Source: string;
  const ExtraDefines: array of string; var NextProbeId: Integer;
  out FileReport: TCoverageFileReport; out InstrumentedSource: string; out Modified: Boolean);

{ Materializes instrumented copies of the project's coverable units into SlotPaths.OverlayDir and
  populates Session with probe metadata, OverlayDirs and ExtraIncludeDirs. }
procedure PrepareProjectCoverageSession(const Compiler: TInstalledCompiler;
  const SlotPaths: TCacheSlotPaths; const BaseManifest, TestManifest: TResolvedManifest;
  out Session: TCoverageSession);

{ Maps any compiler diagnostics pointing into SlotPaths.OverlayDir back to the real project files. }
procedure RemapCoverageDiagnostics(const Session: TCoverageSession;
  var Diagnostics: TCompilerDiagnosticArray);

{ Reads the raw coverage data file written by nikrun_test_coverage (--coverage-out) and computes
  all per-file, per-test, and aggregate statement/branch/declaration counts on Session. }
procedure ApplyCoverageDataFile(var Session: TCoverageSession; const DataFilePath: string);
procedure ApplyCoverageDataText(var Session: TCoverageSession; const RawText: string);

{ Serializes Session into the 'coverage' JSON object of nik test --coverage --json / --json-stream. }
function CoverageSessionToJson(const Session: TCoverageSession): TJSONObject;

{ Writes an LCOV tracefile (SF/FN/FNDA/FNF/FNH/BRDA/BRF/BRH/DA/LF/LH/end_of_record) for Session. }
function BuildCoverageLcov(const Session: TCoverageSession): string;
procedure WriteCoverageLcovFile(const Session: TCoverageSession; const LcovPath: string);

{ Formats a concise human-readable coverage summary line for terminal output. }
function FormatCoverageSummaryLine(const Session: TCoverageSession): string;

implementation

uses
  CodeCache, CodeToolManager, CodeTree, CustomCodeTool, PascalParserTool, BasicCodeTools,
  LinkScanner, ExprEval, SourceLog,
  nik.paths, nik.fs, nik.test.discovery, nik.lsp.workspace, nik.lsp.index, nik.compiler.types;

type
  TSourceInsertion = record
    Offset: Integer;
    Seq: Integer;
    Text: string;
  end;
  TSourceInsertionArray = array of TSourceInsertion;

  TCovToken = record
    CleanStart: Integer;
    CleanEnd: Integer;
    BufStart: Integer;
    BufEnd: Integer;
    Line1: Integer;
    Col1: Integer;
    EndLine1: Integer;
    EndCol1: Integer;
    Text: string;
    Lower: string;
    IsKeywordCapable: Boolean;
  end;
  TCovTokenArray = array of TCovToken;

  TCovInt64Array = array of Int64;
  TCovBoolArray = array of Boolean;

  TRawTestHits = record
    TestId: string;
    Hits: TCovInt64Array;
  end;
  TRawTestHitsArray = array of TRawTestHits;

function IsAsciiIdentStart(Ch: Char): Boolean; inline;
begin
  Result := ((Ch >= 'A') and (Ch <= 'Z')) or ((Ch >= 'a') and (Ch <= 'z')) or (Ch = '_');
end;

function IsAsciiIdentChar(Ch: Char): Boolean; inline;
begin
  Result := IsAsciiIdentStart(Ch) or ((Ch >= '0') and (Ch <= '9'));
end;

function IsTestSupportUnitFileName(const FileName: string): Boolean;
var
  Lower: string;
begin
  Lower := LowerCase(ExtractFileName(FileName));
  Result :=
    ((Length(Lower) > Length('_testkit.pas')) and
     (Copy(Lower, Length(Lower) - Length('_testkit.pas') + 1, Length('_testkit.pas')) = '_testkit.pas')) or
    ((Length(Lower) > Length('.testkit.pas')) and
     (Copy(Lower, Length(Lower) - Length('.testkit.pas') + 1, Length('.testkit.pas')) = '.testkit.pas')) or
    ((Length(Lower) > Length('_testkit.pp')) and
     (Copy(Lower, Length(Lower) - Length('_testkit.pp') + 1, Length('_testkit.pp')) = '_testkit.pp')) or
    ((Length(Lower) > Length('.testkit.pp')) and
     (Copy(Lower, Length(Lower) - Length('.testkit.pp') + 1, Length('.testkit.pp')) = '.testkit.pp'));
end;

function IsPascalUnitExtension(const FileName: string): Boolean;
var
  Ext: string;
begin
  Ext := LowerCase(ExtractFileExt(FileName));
  Result := (Ext = '.pas') or (Ext = '.pp');
end;

function IsExcludedProjectSubdir(const ProjectDir, DirPath: string): Boolean;
var
  NormProj, NormDir, Rel, Seg: string;
  Parts: TStringArray;
  I: Integer;
begin
  NormProj := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(ProjectDir)));
  NormDir := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(DirPath)));
  {$IFDEF WINDOWS}
  if SameText(NormProj, NormDir) then
    Exit(False);
  if not SameText(Copy(NormDir, 1, Length(NormProj) + 1), NormProj + DirectorySeparator) then
    Exit(True);
  {$ELSE}
  if NormProj = NormDir then
    Exit(False);
  if Copy(NormDir, 1, Length(NormProj) + 1) <> NormProj + DirectorySeparator then
    Exit(True);
  {$ENDIF}
  Rel := Copy(NormDir, Length(NormProj) + 2, MaxInt);
  Parts := Rel.Split([DirectorySeparator]);
  for I := 0 to High(Parts) do
  begin
    Seg := LowerCase(Parts[I]);
    if (Seg = '.nik') or (Seg = '.git') or (Seg = 'node_modules') or
       (Seg = '.out') or (Seg = '.work') then
      Exit(True);
    if (I = 0) and (Seg = 'vendor') then
      Exit(True);
  end;
  Result := False;
end;

function SameExpandedPath(const PathA, PathB: string): Boolean;
var
  NormA, NormB: string;
begin
  if (PathA = '') or (PathB = '') then
    Exit(False);
  NormA := ExpandFileName(NormalizeNativeSeparators(PathA));
  NormB := ExpandFileName(NormalizeNativeSeparators(PathB));
  {$IFDEF WINDOWS}
  Result := SameText(NormA, NormB);
  {$ELSE}
  Result := NormA = NormB;
  {$ENDIF}
end;

procedure SortStringsCaseInsensitive(var Items: TStringArray);
var
  I, J: Integer;
  Key: string;
begin
  for I := 1 to High(Items) do
  begin
    Key := Items[I];
    J := I - 1;
    while (J >= 0) and (CompareText(Items[J], Key) > 0) do
    begin
      Items[J + 1] := Items[J];
      Dec(J);
    end;
    Items[J + 1] := Key;
  end;
end;

function DiscoverCoverableUnitFiles(const ProjectDir, BaseEntry: string;
  const BaseUnitPaths: TStringArray): TStringArray;
var
  Roots, DirFiles: TStringArray;
  ResolvedEntry, DirPath, FullFile, BaseLower: string;
  I: Integer;
  SR: TSearchRec;
begin
  Result := nil;
  Roots := TestDiscoveryRoots(ProjectDir, BaseEntry, BaseUnitPaths);
  ResolvedEntry := '';
  if Trim(BaseEntry) <> '' then
    ResolvedEntry := ExpandFileName(ResolveRelativePath(ProjectDir, BaseEntry));

  for I := 0 to High(Roots) do
  begin
    DirPath := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(Roots[I])));
    if (not DirectoryExists(DirPath)) or IsExcludedProjectSubdir(ProjectDir, DirPath) then
      Continue;
    DirFiles := nil;
    if FindFirst(JoinPath(DirPath, '*'), faAnyFile, SR) = 0 then
    begin
      try
        repeat
          if (SR.Attr and faDirectory) <> 0 then
            Continue;
          if not IsPascalUnitExtension(SR.Name) then
            Continue;
          if IsTestUnitFileName(SR.Name) or IsTestSupportUnitFileName(SR.Name) then
            Continue;
          BaseLower := LowerCase(ChangeFileExt(SR.Name, ''));
          if (BaseLower = 'nikmanifest') or (BaseLower = 'nik_test_runner') or
             (BaseLower = 'nikrun_test_reporter') or (BaseLower = 'nikrun_test_coverage') or
             (BaseLower = 'nik_test_cov_init') then
            Continue;
          FullFile := ExpandFileName(JoinPath(DirPath, SR.Name));
          if (ResolvedEntry <> '') and SameExpandedPath(FullFile, ResolvedEntry) then
            Continue;
          AppendString(DirFiles, FullFile);
        until FindNext(SR) <> 0;
      finally
        FindClose(SR);
      end;
    end;
    SortStringsCaseInsensitive(DirFiles);
    for FullFile in DirFiles do
      AppendUniqueDir(Result, FullFile);
  end;
end;

function HasConditionalDirectiveBetween(const Src: string; StartByte, EndByte: Integer): Boolean;
var
  I, Lim, NameStart: Integer;
  DirWord: string;
begin
  Result := False;
  if (StartByte < 1) or (EndByte <= StartByte) then
    Exit;
  Lim := EndByte - 1;
  if Lim > Length(Src) then
    Lim := Length(Src);
  I := StartByte;
  while I <= Lim do
  begin
    NameStart := 0;
    if (Src[I] = '{') and (I < Lim) and (Src[I + 1] = '$') then
      NameStart := I + 2
    else if (Src[I] = '(') and (I + 2 <= Lim) and (Src[I + 1] = '*') and (Src[I + 2] = '$') then
      NameStart := I + 3;

    if NameStart > 0 then
    begin
      I := NameStart;
      while (I <= Lim) and IsAsciiIdentChar(Src[I]) do
        Inc(I);
      DirWord := LowerCase(Copy(Src, NameStart, I - NameStart));
      if (Copy(DirWord, 1, 2) = 'if') or (Copy(DirWord, 1, 4) = 'else') or
         (Copy(DirWord, 1, 3) = 'end') then
        Exit(True);
      Continue;
    end;
    Inc(I);
  end;
end;

procedure SortInsertions(var Edits: TSourceInsertionArray);
var
  I, J: Integer;
  Key: TSourceInsertion;
begin
  for I := 1 to High(Edits) do
  begin
    Key := Edits[I];
    J := I - 1;
    while (J >= 0) and
          ((Edits[J].Offset > Key.Offset) or
           ((Edits[J].Offset = Key.Offset) and (Edits[J].Seq > Key.Seq))) do
    begin
      Edits[J + 1] := Edits[J];
      Dec(J);
    end;
    Edits[J + 1] := Key;
  end;
end;

function ApplyInsertions(const Original: string; var Edits: TSourceInsertionArray): string;
var
  ActiveCount, I, OutLen, Cursor, PosOut, ChunkLen: Integer;
begin
  ActiveCount := 0;
  OutLen := Length(Original);
  for I := 0 to High(Edits) do
    if (Edits[I].Offset >= 1) and (Edits[I].Offset <= Length(Original) + 1) and (Edits[I].Text <> '') then
    begin
      Inc(ActiveCount);
      Inc(OutLen, Length(Edits[I].Text));
    end;
  if ActiveCount = 0 then
    Exit(Original);

  SortInsertions(Edits);
  SetLength(Result, OutLen);
  Cursor := 1;
  PosOut := 1;
  for I := 0 to High(Edits) do
  begin
    if (Edits[I].Offset < 1) or (Edits[I].Offset > Length(Original) + 1) or (Edits[I].Text = '') then
      Continue;
    ChunkLen := Edits[I].Offset - Cursor;
    if ChunkLen > 0 then
    begin
      Move(Original[Cursor], Result[PosOut], ChunkLen);
      Inc(PosOut, ChunkLen);
      Cursor := Edits[I].Offset;
    end;
    ChunkLen := Length(Edits[I].Text);
    Move(Edits[I].Text[1], Result[PosOut], ChunkLen);
    Inc(PosOut, ChunkLen);
  end;
  ChunkLen := Length(Original) - Cursor + 1;
  if ChunkLen > 0 then
    Move(Original[Cursor], Result[PosOut], ChunkLen);
end;

procedure InstrumentUnitBuffer(Tool: TCodeTool; Buf: TCodeBuffer; const FilePath: string;
  var NextProbeId: Integer; out FileReport: TCoverageFileReport; out InstrumentedSource: string;
  out Modified: Boolean);
var
  RootNode, InterfaceNode, ImplNode, InitNode, FinalNode, UsesNode, Child: TCodeTreeNode;
  Edits: TSourceInsertionArray;
  EditCount, NextSeq, InitialProbeId: Integer;
  SrcText: string;

  function ReserveEdit(Offset: Integer; const Text: string): Integer;
  begin
    if EditCount >= Length(Edits) then
    begin
      if Length(Edits) = 0 then
        SetLength(Edits, 64)
      else
        SetLength(Edits, Length(Edits) * 2);
    end;
    Result := EditCount;
    Inc(EditCount);
    Inc(NextSeq);
    Edits[Result].Offset := Offset;
    Edits[Result].Seq := NextSeq;
    Edits[Result].Text := Text;
  end;

  function CleanSpanToBuf(CleanStart, CleanEnd: Integer;
    out BufStart, BufEnd, Line1, Col1, EndLine1, EndCol1: Integer): Boolean;
  var
    StartPos, EndPos: TCodePosition;
    LastClean: Integer;
  begin
    Result := False;
    BufStart := 0;
    BufEnd := 0;
    Line1 := 0;
    Col1 := 0;
    EndLine1 := 0;
    EndCol1 := 0;
    if (CleanStart <= 0) or (CleanEnd <= CleanStart) then
      Exit;
    LastClean := CleanEnd - 1;
    if (not Tool.CleanPosToCodePos(CleanStart, StartPos)) or (StartPos.Code <> Buf) then
      Exit;
    if (not Tool.CleanPosToCodePos(LastClean, EndPos)) or (EndPos.Code <> Buf) then
      Exit;
    if EndPos.P < StartPos.P then
      Exit;
    BufStart := StartPos.P;
    BufEnd := EndPos.P + 1;
    Buf.AbsoluteToLineCol(BufStart, Line1, Col1);
    Buf.AbsoluteToLineCol(BufEnd, EndLine1, EndCol1);
    Result := True;
  end;

  function ExtractTokens(CleanStart, CleanEnd: Integer): TCovTokenArray;
  var
    Count: Integer;
    PrevWasDot: Boolean;
    Tok: TCovToken;
  begin
    Result := nil;
    Count := 0;
    if (CleanStart <= 0) or (CleanEnd <= CleanStart) then
      Exit;
    PrevWasDot := False;
    Tool.MoveCursorToCleanPos(CleanStart);
    while True do
    begin
      Tool.ReadNextAtom;
      if (Tool.CurPos.StartPos <= 0) or (Tool.CurPos.StartPos >= CleanEnd) then
        Break;
      Tok := Default(TCovToken);
      Tok.CleanStart := Tool.CurPos.StartPos;
      Tok.CleanEnd := Tool.CurPos.EndPos;
      Tok.Text := Tool.GetAtom;
      Tok.Lower := LowerCase(Tok.Text);
      Tok.IsKeywordCapable := (Tok.Text <> '') and (Tok.Text[1] <> '&') and
        (not PrevWasDot) and IsAsciiIdentStart(Tok.Text[1]);
      CleanSpanToBuf(Tok.CleanStart, Tok.CleanEnd, Tok.BufStart, Tok.BufEnd,
        Tok.Line1, Tok.Col1, Tok.EndLine1, Tok.EndCol1);

      if Count >= Length(Result) then
      begin
        if Length(Result) = 0 then
          SetLength(Result, 64)
        else
          SetLength(Result, Length(Result) * 2);
      end;
      Result[Count] := Tok;
      Inc(Count);

      PrevWasDot := Tok.Text = '.';
    end;
    SetLength(Result, Count);
  end;

  function AllocProbe: Integer;
  begin
    Result := NextProbeId;
    Inc(NextProbeId);
  end;

  function AddStatementEntry(ProbeId, Line1, Col1, EndLine1, EndCol1: Integer): Integer;
  begin
    Result := Length(FileReport.Statements);
    SetLength(FileReport.Statements, Result + 1);
    FileReport.Statements[Result] := Default(TCoverageStatementInfo);
    FileReport.Statements[Result].ProbeId := ProbeId;
    FileReport.Statements[Result].Line := Line1;
    FileReport.Statements[Result].Column := Col1;
    FileReport.Statements[Result].EndLine := EndLine1;
    FileReport.Statements[Result].EndColumn := EndCol1;
  end;

  procedure AddBranchToStatement(StmtIdx, ProbeId, ImplicitOfStmtProbeId: Integer;
    const LabelText: string; Line1, Col1, EndLine1, EndCol1: Integer);
  var
    N: Integer;
  begin
    if (StmtIdx < 0) or (StmtIdx > High(FileReport.Statements)) then
      Exit;
    N := Length(FileReport.Statements[StmtIdx].Branches);
    SetLength(FileReport.Statements[StmtIdx].Branches, N + 1);
    FileReport.Statements[StmtIdx].Branches[N] := Default(TCoverageBranchInfo);
    FileReport.Statements[StmtIdx].Branches[N].ProbeId := ProbeId;
    FileReport.Statements[StmtIdx].Branches[N].ImplicitElseOfStmtProbeId := ImplicitOfStmtProbeId;
    FileReport.Statements[StmtIdx].Branches[N].LabelText := LabelText;
    FileReport.Statements[StmtIdx].Branches[N].Line := Line1;
    FileReport.Statements[StmtIdx].Branches[N].Column := Col1;
    FileReport.Statements[StmtIdx].Branches[N].EndLine := EndLine1;
    FileReport.Statements[StmtIdx].Branches[N].EndColumn := EndCol1;
  end;

  procedure InstrumentTokenStream(const Tokens: TCovTokenArray; StartIndex, EndIndexExclusive: Integer;
    HasLabels: Boolean);
  var
    Idx: Integer;

    function IsKw(At: Integer; const Kw: string): Boolean;
    begin
      Result := (At >= StartIndex) and (At < EndIndexExclusive) and
        Tokens[At].IsKeywordCapable and (Tokens[At].Lower = Kw);
    end;

    function IsSym(At: Integer; const Sym: string): Boolean;
    begin
      Result := (At >= StartIndex) and (At < EndIndexExclusive) and
        (not Tokens[At].IsKeywordCapable) and (Tokens[At].Text = Sym);
    end;

    function IsStmtTerm(At: Integer): Boolean;
    begin
      Result := (At >= EndIndexExclusive) or IsSym(At, ';') or IsKw(At, 'end') or
        IsKw(At, 'else') or IsKw(At, 'otherwise') or IsKw(At, 'until') or
        IsKw(At, 'except') or IsKw(At, 'finally');
    end;

    procedure ParseStmtSeq(StopOnElse: Boolean); forward;
    procedure ParseNonCompoundStmt(StmtIndex: Integer; out EndTok: Integer); forward;

    procedure SkipAsmBlock;
    var
      BrDepth: Integer;
    begin
      if IsKw(Idx, 'asm') then
        Inc(Idx);
      while (Idx < EndIndexExclusive) and (not IsKw(Idx, 'end')) do
        Inc(Idx);
      if IsKw(Idx, 'end') then
        Inc(Idx);
      // Optional register clobber list: asm ... end ['rax', 'rcx']
      if IsSym(Idx, '[') then
      begin
        BrDepth := 0;
        while Idx < EndIndexExclusive do
        begin
          if IsSym(Idx, '[') then
            Inc(BrDepth)
          else if IsSym(Idx, ']') then
          begin
            Dec(BrDepth);
            Inc(Idx);
            if BrDepth <= 0 then
              Break;
            Continue;
          end;
          Inc(Idx);
        end;
      end;
    end;

    procedure ParseBeginBlock(EntryProbeId: Integer);
    var
      BeginTok: Integer;
    begin
      if not IsKw(Idx, 'begin') then
        Exit;
      BeginTok := Idx;
      Inc(Idx);
      if (EntryProbeId >= 0) and (Tokens[BeginTok].BufEnd > 0) then
        ReserveEdit(Tokens[BeginTok].BufEnd, ' NikCovHit(' + IntToStr(EntryProbeId) + ');');
      ParseStmtSeq(False);
      if IsKw(Idx, 'end') then
        Inc(Idx);
    end;

    procedure SkipHeaderUntilKeyword(const TargetKw: string);
    var
      ParenDepth, BracketDepth: Integer;
    begin
      ParenDepth := 0;
      BracketDepth := 0;
      while Idx < EndIndexExclusive do
      begin
        if (ParenDepth = 0) and (BracketDepth = 0) then
        begin
          if IsKw(Idx, TargetKw) then
            Break;
          if IsSym(Idx, ';') or IsKw(Idx, 'end') then
            Break;
        end;
        if IsSym(Idx, '(') then
          Inc(ParenDepth)
        else if IsSym(Idx, ')') and (ParenDepth > 0) then
          Dec(ParenDepth)
        else if IsSym(Idx, '[') then
          Inc(BracketDepth)
        else if IsSym(Idx, ']') and (BracketDepth > 0) then
          Dec(BracketDepth);
        Inc(Idx);
      end;
    end;

    procedure SkipSimpleExpr;
    var
      ParenDepth, BracketDepth, AnonBlockDepth: Integer;
    begin
      ParenDepth := 0;
      BracketDepth := 0;
      AnonBlockDepth := 0;
      while Idx < EndIndexExclusive do
      begin
        if (ParenDepth = 0) and (BracketDepth = 0) and (AnonBlockDepth = 0) and IsStmtTerm(Idx) then
          Break;
        if IsSym(Idx, '(') then
          Inc(ParenDepth)
        else if IsSym(Idx, ')') and (ParenDepth > 0) then
          Dec(ParenDepth)
        else if IsSym(Idx, '[') then
          Inc(BracketDepth)
        else if IsSym(Idx, ']') and (BracketDepth > 0) then
          Dec(BracketDepth)
        else if (ParenDepth = 0) and (BracketDepth = 0) then
        begin
          if IsKw(Idx, 'begin') or IsKw(Idx, 'try') or IsKw(Idx, 'case') or IsKw(Idx, 'asm') then
            Inc(AnonBlockDepth)
          else if IsKw(Idx, 'end') and (AnonBlockDepth > 0) then
            Dec(AnonBlockDepth);
        end;
        Inc(Idx);
      end;
    end;

    procedure ParseSubStmt(ParentStmtIndex: Integer; const BranchLabel: string; RecordBranch: Boolean);
    var
      StartTok, EndTok, ProbeId, StmtIdx, PrefixSlot, PrevStmtLen, PrevBranchLen: Integer;
      CanWrap: Boolean;
    begin
      if HasLabels and (Idx + 1 < EndIndexExclusive) and IsSym(Idx + 1, ':') then
        Inc(Idx, 2);

      // Empty branch body (e.g. '1: ;' or 'if C then else Foo')
      if IsStmtTerm(Idx) then
      begin
        if RecordBranch and (Idx > StartIndex) and (Tokens[Idx - 1].BufEnd > 0) then
        begin
          ProbeId := AllocProbe;
          AddBranchToStatement(ParentStmtIndex, ProbeId, -1, BranchLabel,
            Tokens[Idx - 1].Line1, Tokens[Idx - 1].Col1,
            Tokens[Idx - 1].EndLine1, Tokens[Idx - 1].EndCol1);
          ReserveEdit(Tokens[Idx - 1].BufEnd, ' NikCovHit(' + IntToStr(ProbeId) + ')');
        end;
        Exit;
      end;

      if IsKw(Idx, 'begin') then
      begin
        if RecordBranch and (Tokens[Idx].BufEnd > 0) then
        begin
          ProbeId := AllocProbe;
          AddBranchToStatement(ParentStmtIndex, ProbeId, -1, BranchLabel,
            Tokens[Idx].Line1, Tokens[Idx].Col1, Tokens[Idx].EndLine1, Tokens[Idx].EndCol1);
          ParseBeginBlock(ProbeId);
        end
        else
          ParseBeginBlock(-1);
        Exit;
      end;

      if IsKw(Idx, 'asm') then
      begin
        SkipAsmBlock;
        Exit;
      end;

      StartTok := Idx;
      PrevStmtLen := Length(FileReport.Statements);
      PrevBranchLen := 0;
      if (ParentStmtIndex >= 0) and (ParentStmtIndex <= High(FileReport.Statements)) then
        PrevBranchLen := Length(FileReport.Statements[ParentStmtIndex].Branches);

      PrefixSlot := ReserveEdit(0, '');
      ProbeId := AllocProbe;
      StmtIdx := AddStatementEntry(ProbeId, Tokens[StartTok].Line1, Tokens[StartTok].Col1,
        Tokens[StartTok].EndLine1, Tokens[StartTok].EndCol1);
      if RecordBranch then
        AddBranchToStatement(ParentStmtIndex, ProbeId, -1, BranchLabel,
          Tokens[StartTok].Line1, Tokens[StartTok].Col1,
          Tokens[StartTok].EndLine1, Tokens[StartTok].EndCol1);

      ParseNonCompoundStmt(StmtIdx, EndTok);
      FileReport.Statements[StmtIdx].EndLine := Tokens[EndTok].EndLine1;
      FileReport.Statements[StmtIdx].EndColumn := Tokens[EndTok].EndCol1;

      CanWrap := (Tokens[StartTok].BufStart > 0) and (Tokens[EndTok].BufEnd >= Tokens[StartTok].BufStart) and
        (not HasConditionalDirectiveBetween(SrcText, Tokens[StartTok].BufStart, Tokens[EndTok].BufEnd));
      if CanWrap then
      begin
        Edits[PrefixSlot].Offset := Tokens[StartTok].BufStart;
        Edits[PrefixSlot].Text := 'begin NikCovHit(' + IntToStr(ProbeId) + '); ';
        ReserveEdit(Tokens[EndTok].BufEnd, ' end');
      end
      else
      begin
        // Leave directive-split unbraced statement unwrapped; keep any valid inner probes
        if RecordBranch and (ParentStmtIndex >= 0) and (ParentStmtIndex <= High(FileReport.Statements)) then
          SetLength(FileReport.Statements[ParentStmtIndex].Branches, PrevBranchLen);
        if Length(FileReport.Statements) = PrevStmtLen + 1 then
          SetLength(FileReport.Statements, PrevStmtLen);
      end;
    end;

    procedure ParseNonCompoundStmt(StmtIndex: Integer; out EndTok: Integer);
    var
      StartTok, ElseTok, ParenDepth, BracketDepth, CaseElseProbe: Integer;
      PrevBranchCount: Integer;
    begin
      StartTok := Idx;
      if IsKw(Idx, 'if') then
      begin
        Inc(Idx);
        SkipHeaderUntilKeyword('then');
        if IsKw(Idx, 'then') then
        begin
          Inc(Idx);
          PrevBranchCount := 0;
          if (StmtIndex >= 0) and (StmtIndex <= High(FileReport.Statements)) then
            PrevBranchCount := Length(FileReport.Statements[StmtIndex].Branches);
          ParseSubStmt(StmtIndex, 'then', True);
          if IsKw(Idx, 'else') then
          begin
            Inc(Idx);
            ParseSubStmt(StmtIndex, 'else', True);
          end
          else if (StmtIndex >= 0) and (StmtIndex <= High(FileReport.Statements)) and
                  (Length(FileReport.Statements[StmtIndex].Branches) > PrevBranchCount) and
                  (FileReport.Statements[StmtIndex].ProbeId >= 0) then
          begin
            // Implicit false ('else') branch when 'if' has no 'else' clause
            AddBranchToStatement(StmtIndex,
              FileReport.Statements[StmtIndex].Branches[PrevBranchCount].ProbeId,
              FileReport.Statements[StmtIndex].ProbeId,
              'else',
              Tokens[StartTok].Line1, Tokens[StartTok].Col1,
              Tokens[StartTok].EndLine1, Tokens[StartTok].EndCol1);
          end;
        end;
      end
      else if IsKw(Idx, 'while') or IsKw(Idx, 'for') or IsKw(Idx, 'with') then
      begin
        Inc(Idx);
        SkipHeaderUntilKeyword('do');
        if IsKw(Idx, 'do') then
        begin
          Inc(Idx);
          ParseSubStmt(StmtIndex, '', False);
        end;
      end
      else if IsKw(Idx, 'repeat') then
      begin
        Inc(Idx);
        ParseStmtSeq(False);
        if IsKw(Idx, 'until') then
        begin
          Inc(Idx);
          SkipSimpleExpr;
        end;
      end
      else if IsKw(Idx, 'try') then
      begin
        Inc(Idx);
        ParseStmtSeq(False);
        if IsKw(Idx, 'finally') then
        begin
          Inc(Idx);
          ParseStmtSeq(False);
        end
        else if IsKw(Idx, 'except') then
        begin
          Inc(Idx);
          if IsKw(Idx, 'on') then
          begin
            while IsKw(Idx, 'on') do
            begin
              Inc(Idx);
              SkipHeaderUntilKeyword('do');
              if IsKw(Idx, 'do') then
              begin
                Inc(Idx);
                ParseSubStmt(StmtIndex, 'except', False);
              end;
              while IsSym(Idx, ';') do
                Inc(Idx);
            end;
            if IsKw(Idx, 'else') or IsKw(Idx, 'otherwise') then
            begin
              Inc(Idx);
              ParseStmtSeq(False);
            end;
          end
          else if IsKw(Idx, 'else') or IsKw(Idx, 'otherwise') then
          begin
            Inc(Idx);
            ParseStmtSeq(False);
          end
          else
            ParseStmtSeq(False);
        end;
        if IsKw(Idx, 'end') then
          Inc(Idx);
      end
      else if IsKw(Idx, 'case') then
      begin
        Inc(Idx);
        SkipHeaderUntilKeyword('of');
        if IsKw(Idx, 'of') then
        begin
          Inc(Idx);
          while (Idx < EndIndexExclusive) and (not IsKw(Idx, 'end')) and
                (not IsKw(Idx, 'else')) and (not IsKw(Idx, 'otherwise')) do
          begin
            if IsSym(Idx, ';') then
            begin
              Inc(Idx);
              Continue;
            end;
            ParenDepth := 0;
            BracketDepth := 0;
            while Idx < EndIndexExclusive do
            begin
              if (ParenDepth = 0) and (BracketDepth = 0) then
              begin
                if IsSym(Idx, ':') then
                  Break;
                if IsKw(Idx, 'end') or IsKw(Idx, 'else') or IsKw(Idx, 'otherwise') then
                  Break;
              end;
              if IsSym(Idx, '(') then
                Inc(ParenDepth)
              else if IsSym(Idx, ')') and (ParenDepth > 0) then
                Dec(ParenDepth)
              else if IsSym(Idx, '[') then
                Inc(BracketDepth)
              else if IsSym(Idx, ']') and (BracketDepth > 0) then
                Dec(BracketDepth);
              Inc(Idx);
            end;
            if not IsSym(Idx, ':') then
              Break;
            Inc(Idx);
            ParseSubStmt(StmtIndex, 'case', True);
            if IsSym(Idx, ';') then
              Inc(Idx);
          end;
          if IsKw(Idx, 'else') or IsKw(Idx, 'otherwise') then
          begin
            ElseTok := Idx;
            Inc(Idx);
            if Tokens[ElseTok].BufEnd > 0 then
            begin
              CaseElseProbe := AllocProbe;
              AddBranchToStatement(StmtIndex, CaseElseProbe, -1, 'else',
                Tokens[ElseTok].Line1, Tokens[ElseTok].Col1,
                Tokens[ElseTok].EndLine1, Tokens[ElseTok].EndCol1);
              ReserveEdit(Tokens[ElseTok].BufEnd, ' NikCovHit(' + IntToStr(CaseElseProbe) + ');');
            end;
            ParseStmtSeq(False);
          end;
        end;
        if IsKw(Idx, 'end') then
          Inc(Idx);
      end
      else
        SkipSimpleExpr;

      if Idx > StartTok then
        EndTok := Idx - 1
      else
        EndTok := StartTok;
    end;

    procedure ParseStmtSeq(StopOnElse: Boolean);
    var
      StartTok, EndTok, ProbeId, StmtIdx: Integer;
    begin
      while Idx < EndIndexExclusive do
      begin
        if IsKw(Idx, 'end') or IsKw(Idx, 'until') or IsKw(Idx, 'except') or IsKw(Idx, 'finally') then
          Break;
        if IsKw(Idx, 'else') or IsKw(Idx, 'otherwise') then
        begin
          if StopOnElse then
            Break;
          Inc(Idx);
          Continue;
        end;
        if IsSym(Idx, ';') then
        begin
          Inc(Idx);
          Continue;
        end;
        if HasLabels and (Idx + 1 < EndIndexExclusive) and IsSym(Idx + 1, ':') then
        begin
          Inc(Idx, 2);
          Continue;
        end;

        if IsKw(Idx, 'begin') then
          ParseBeginBlock(-1)
        else if IsKw(Idx, 'asm') then
          SkipAsmBlock
        else
        begin
          StartTok := Idx;
          if Tokens[StartTok].BufStart > 0 then
          begin
            ProbeId := AllocProbe;
            StmtIdx := AddStatementEntry(ProbeId, Tokens[StartTok].Line1, Tokens[StartTok].Col1,
              Tokens[StartTok].EndLine1, Tokens[StartTok].EndCol1);
            ReserveEdit(Tokens[StartTok].BufStart, 'NikCovHit(' + IntToStr(ProbeId) + '); ');
            ParseNonCompoundStmt(StmtIdx, EndTok);
            FileReport.Statements[StmtIdx].EndLine := Tokens[EndTok].EndLine1;
            FileReport.Statements[StmtIdx].EndColumn := Tokens[EndTok].EndCol1;
          end
          else
            ParseNonCompoundStmt(-1, EndTok);
        end;

        while IsSym(Idx, ';') do
          Inc(Idx);
      end;
    end;

  begin
    Idx := StartIndex;
    ParseStmtSeq(False);
  end;

  function ProcedureHasPureModifier(ProcNode, HeadNode: TCodeTreeNode): Boolean;
  var
    ScanEnd: Integer;
    ChildNode: TCodeTreeNode;
  begin
    Result := False;
    if (HeadNode = nil) or (HeadNode.EndPos <= 0) then
      Exit;
    ScanEnd := ProcNode.EndPos;
    ChildNode := HeadNode.NextBrother;
    while ChildNode <> nil do
    begin
      if ChildNode.Desc in [ctnVarSection, ctnConstSection, ctnTypeSection, ctnLabelSection,
                            ctnResStrSection, ctnProcedure, ctnBeginBlock, ctnAsmBlock] then
      begin
        ScanEnd := ChildNode.StartPos;
        Break;
      end;
      ChildNode := ChildNode.NextBrother;
    end;
    if ScanEnd <= HeadNode.EndPos then
      Exit;
    Tool.MoveCursorToCleanPos(HeadNode.EndPos);
    while True do
    begin
      Tool.ReadNextAtom;
      if (Tool.CurPos.StartPos <= 0) or (Tool.CurPos.StartPos >= ScanEnd) then
        Break;
      if Tool.AtomIs('pure') then
        Exit(True);
    end;
  end;

  procedure InstrumentProcedureNode(ProcNode: TCodeTreeNode);
  var
    Sub, HeadNode, BeginNode: TCodeTreeNode;
    HasLabels: Boolean;
    Tokens: TCovTokenArray;
    DeclProbeId, N, BufS, BufE, L1, C1, EL1, EC1: Integer;
    DeclName: string;
  begin
    HeadNode := nil;
    BeginNode := nil;
    HasLabels := False;
    Sub := ProcNode.FirstChild;
    while Sub <> nil do
    begin
      case Sub.Desc of
        ctnProcedureHead: HeadNode := Sub;
        ctnBeginBlock:    BeginNode := Sub;
        ctnLabelSection:  HasLabels := True;
        ctnProcedure:     InstrumentProcedureNode(Sub);
      else
        // Other child sections
      end;
      Sub := Sub.NextBrother;
    end;

    if (BeginNode = nil) or ProcedureHasPureModifier(ProcNode, HeadNode) then
      Exit;

    Tokens := ExtractTokens(BeginNode.StartPos, BeginNode.EndPos);
    if (Length(Tokens) < 2) or (Tokens[0].Lower <> 'begin') then
      Exit;

    if (Tokens[0].BufEnd > 0) and
       CleanSpanToBuf(ProcNode.StartPos, BeginNode.EndPos, BufS, BufE, L1, C1, EL1, EC1) then
    begin
      DeclName := Trim(Tool.ExtractProcName(ProcNode, []));
      if DeclName = '' then
        DeclName := '<procedure>';
      DeclProbeId := AllocProbe;
      N := Length(FileReport.Declarations);
      SetLength(FileReport.Declarations, N + 1);
      FileReport.Declarations[N] := Default(TCoverageDeclarationInfo);
      FileReport.Declarations[N].ProbeId := DeclProbeId;
      FileReport.Declarations[N].Name := DeclName;
      FileReport.Declarations[N].Line := L1;
      FileReport.Declarations[N].Column := C1;
      FileReport.Declarations[N].EndLine := EL1;
      FileReport.Declarations[N].EndColumn := EC1;
      ReserveEdit(Tokens[0].BufEnd, ' NikCovHit(' + IntToStr(DeclProbeId) + ');');
    end;

    // Tokens[0] is 'begin'; Tokens[High(Tokens)] is closing 'end'
    if Length(Tokens) > 2 then
      InstrumentTokenStream(Tokens, 1, Length(Tokens) - 1, HasLabels);
  end;

  procedure WalkImplNodes(FirstNode: TCodeTreeNode);
  var
    Cur: TCodeTreeNode;
  begin
    Cur := FirstNode;
    while Cur <> nil do
    begin
      if Cur.Desc = ctnProcedure then
        InstrumentProcedureNode(Cur);
      Cur := Cur.NextBrother;
    end;
  end;

  procedure InstrumentSectionNode(SecNode: TCodeTreeNode; const KeywordLower: string);
  var
    Tokens: TCovTokenArray;
    StartIdx: Integer;
  begin
    if SecNode = nil then
      Exit;
    Tokens := ExtractTokens(SecNode.StartPos, SecNode.EndPos);
    if Length(Tokens) = 0 then
      Exit;
    StartIdx := 0;
    if Tokens[0].Lower = KeywordLower then
      StartIdx := 1;
    if StartIdx < Length(Tokens) then
      InstrumentTokenStream(Tokens, StartIdx, Length(Tokens), False);
  end;

  function AlreadyUsesCoverageUnit(UsesSec: TCodeTreeNode): Boolean;
  var
    U: TCodeTreeNode;
  begin
    Result := False;
    if UsesSec = nil then
      Exit;
    U := UsesSec.FirstChild;
    while U <> nil do
    begin
      if (U.Desc = ctnUseUnit) and SameText(Trim(Tool.ExtractNode(U, [])), 'nikrun_test_coverage') then
        Exit(True);
      U := U.NextBrother;
    end;
  end;

var
  HeadTokens: TCovTokenArray;
begin
  FileReport := Default(TCoverageFileReport);
  FileReport.FilePath := FilePath;
  FileReport.UnitName := ChangeFileExt(ExtractFileName(FilePath), '');
  InstrumentedSource := Buf.Source;
  Modified := False;

  if (Tool = nil) or (Tool.Tree = nil) or (Tool.Tree.Root = nil) then
    Exit;
  RootNode := Tool.Tree.Root;
  if RootNode.Desc <> ctnUnit then
    Exit;
  if Trim(Tool.GetSourceName(False)) <> '' then
    FileReport.UnitName := Trim(Tool.GetSourceName(False));

  InterfaceNode := nil;
  ImplNode := nil;
  InitNode := nil;
  FinalNode := nil;
  Child := RootNode;
  while Child <> nil do
  begin
    case Child.Desc of
      ctnInterface:      InterfaceNode := Child;
      ctnImplementation: ImplNode := Child;
      ctnInitialization: InitNode := Child;
      ctnFinalization:   FinalNode := Child;
    else
      // Other top-level node (e.g. ctnUnit, ctnEndPoint)
    end;
    Child := Child.NextBrother;
  end;

  if InterfaceNode = nil then
    Exit;

  SrcText := Buf.Source;
  Edits := nil;
  EditCount := 0;
  NextSeq := 0;
  InitialProbeId := NextProbeId;

  if ImplNode <> nil then
    WalkImplNodes(ImplNode.FirstChild);
  InstrumentSectionNode(InitNode, 'initialization');
  InstrumentSectionNode(FinalNode, 'finalization');

  if (NextProbeId = InitialProbeId) or (EditCount = 0) then
    Exit;

  // Inject 'nikrun_test_coverage' into the interface uses section on the exact same line
  UsesNode := nil;
  Child := InterfaceNode.FirstChild;
  while Child <> nil do
  begin
    if Child.Desc = ctnUsesSection then
    begin
      UsesNode := Child;
      Break;
    end;
    Child := Child.NextBrother;
  end;

  if not AlreadyUsesCoverageUnit(UsesNode) then
  begin
    if UsesNode <> nil then
    begin
      HeadTokens := ExtractTokens(UsesNode.StartPos, UsesNode.EndPos);
      if (Length(HeadTokens) > 0) and (HeadTokens[0].Lower = 'uses') and (HeadTokens[0].BufEnd > 0) then
        ReserveEdit(HeadTokens[0].BufEnd, ' nikrun_test_coverage,')
      else
        Exit;
    end
    else
    begin
      HeadTokens := ExtractTokens(InterfaceNode.StartPos, InterfaceNode.StartPos + 32);
      if (Length(HeadTokens) > 0) and (HeadTokens[0].Lower = 'interface') and (HeadTokens[0].BufEnd > 0) then
        ReserveEdit(HeadTokens[0].BufEnd, ' uses nikrun_test_coverage;')
      else
        Exit;
    end;
  end;

  SetLength(Edits, EditCount);
  InstrumentedSource := ApplyInsertions(SrcText, Edits);
  Modified := True;
end;

function HitOf(Id: Integer; const Arr: TCovInt64Array): Int64; inline;
begin
  if (Id >= 0) and (Id <= High(Arr)) then
    Result := Arr[Id]
  else
    Result := 0;
end;

procedure RecomputeCoverageCounts(var Session: TCoverageSession;
  const TotalHits: TCovInt64Array; const RawTests: TRawTestHitsArray);
var
  FI, SI, BI, DI, TI, ProbeId, ImpProbeId: Integer;
  StmtCov, StmtTot, BrCov, BrTot, DeclCov, DeclTot: Integer;
  AllStmtCov, AllStmtTot, AllBrCov, AllBrTot, AllDeclCov, AllDeclTot: Integer;
  StmtVal, BrVal, DeclVal: Int64;
  StmtPairs, DeclPairs: TCoveragePerTestPairArray;
  BrTriples: TCoveragePerTestBranchTripleArray;
  Entry: TCoveragePerTestFileEntry;
begin
  AllStmtCov := 0;
  AllStmtTot := 0;
  AllBrCov := 0;
  AllBrTot := 0;
  AllDeclCov := 0;
  AllDeclTot := 0;

  for FI := 0 to High(Session.Files) do
  begin
    StmtCov := 0;
    StmtTot := Length(Session.Files[FI].Statements);
    BrCov := 0;
    BrTot := 0;
    for SI := 0 to High(Session.Files[FI].Statements) do
    begin
      ProbeId := Session.Files[FI].Statements[SI].ProbeId;
      StmtVal := HitOf(ProbeId, TotalHits);
      Session.Files[FI].Statements[SI].Count := StmtVal;
      if StmtVal > 0 then
        Inc(StmtCov);

      for BI := 0 to High(Session.Files[FI].Statements[SI].Branches) do
      begin
        Inc(BrTot);
        ProbeId := Session.Files[FI].Statements[SI].Branches[BI].ProbeId;
        ImpProbeId := Session.Files[FI].Statements[SI].Branches[BI].ImplicitElseOfStmtProbeId;
        if ImpProbeId >= 0 then
        begin
          BrVal := HitOf(ImpProbeId, TotalHits) - HitOf(ProbeId, TotalHits);
          if BrVal < 0 then
            BrVal := 0;
        end
        else
          BrVal := HitOf(ProbeId, TotalHits);
        Session.Files[FI].Statements[SI].Branches[BI].Count := BrVal;
        if BrVal > 0 then
          Inc(BrCov);
      end;
    end;

    DeclCov := 0;
    DeclTot := Length(Session.Files[FI].Declarations);
    for DI := 0 to High(Session.Files[FI].Declarations) do
    begin
      ProbeId := Session.Files[FI].Declarations[DI].ProbeId;
      DeclVal := HitOf(ProbeId, TotalHits);
      Session.Files[FI].Declarations[DI].Count := DeclVal;
      if DeclVal > 0 then
        Inc(DeclCov);
    end;

    Session.Files[FI].StatementsCount.Covered := StmtCov;
    Session.Files[FI].StatementsCount.Total := StmtTot;
    Session.Files[FI].BranchesCount.Covered := BrCov;
    Session.Files[FI].BranchesCount.Total := BrTot;
    Session.Files[FI].DeclarationsCount.Covered := DeclCov;
    Session.Files[FI].DeclarationsCount.Total := DeclTot;

    Session.Files[FI].PerTest := nil;
    for TI := 0 to High(RawTests) do
    begin
      StmtPairs := nil;
      DeclPairs := nil;
      BrTriples := nil;

      for SI := 0 to High(Session.Files[FI].Statements) do
      begin
        ProbeId := Session.Files[FI].Statements[SI].ProbeId;
        StmtVal := HitOf(ProbeId, RawTests[TI].Hits);
        if StmtVal > 0 then
        begin
          SetLength(StmtPairs, Length(StmtPairs) + 1);
          StmtPairs[High(StmtPairs)].Index := SI;
          StmtPairs[High(StmtPairs)].Count := StmtVal;
        end;

        for BI := 0 to High(Session.Files[FI].Statements[SI].Branches) do
        begin
          ProbeId := Session.Files[FI].Statements[SI].Branches[BI].ProbeId;
          ImpProbeId := Session.Files[FI].Statements[SI].Branches[BI].ImplicitElseOfStmtProbeId;
          if ImpProbeId >= 0 then
          begin
            BrVal := HitOf(ImpProbeId, RawTests[TI].Hits) - HitOf(ProbeId, RawTests[TI].Hits);
            if BrVal < 0 then
              BrVal := 0;
          end
          else
            BrVal := HitOf(ProbeId, RawTests[TI].Hits);
          if BrVal > 0 then
          begin
            SetLength(BrTriples, Length(BrTriples) + 1);
            BrTriples[High(BrTriples)].StmtIndex := SI;
            BrTriples[High(BrTriples)].BranchIndex := BI;
            BrTriples[High(BrTriples)].Count := BrVal;
          end;
        end;
      end;

      for DI := 0 to High(Session.Files[FI].Declarations) do
      begin
        ProbeId := Session.Files[FI].Declarations[DI].ProbeId;
        DeclVal := HitOf(ProbeId, RawTests[TI].Hits);
        if DeclVal > 0 then
        begin
          SetLength(DeclPairs, Length(DeclPairs) + 1);
          DeclPairs[High(DeclPairs)].Index := DI;
          DeclPairs[High(DeclPairs)].Count := DeclVal;
        end;
      end;

      if (Length(StmtPairs) > 0) or (Length(DeclPairs) > 0) or (Length(BrTriples) > 0) then
      begin
        Entry := Default(TCoveragePerTestFileEntry);
        Entry.TestId := RawTests[TI].TestId;
        Entry.Statements := StmtPairs;
        Entry.Declarations := DeclPairs;
        Entry.Branches := BrTriples;
        SetLength(Session.Files[FI].PerTest, Length(Session.Files[FI].PerTest) + 1);
        Session.Files[FI].PerTest[High(Session.Files[FI].PerTest)] := Entry;
      end;
    end;

    Inc(AllStmtCov, StmtCov);
    Inc(AllStmtTot, StmtTot);
    Inc(AllBrCov, BrCov);
    Inc(AllBrTot, BrTot);
    Inc(AllDeclCov, DeclCov);
    Inc(AllDeclTot, DeclTot);
  end;

  Session.StatementsCount.Covered := AllStmtCov;
  Session.StatementsCount.Total := AllStmtTot;
  Session.BranchesCount.Covered := AllBrCov;
  Session.BranchesCount.Total := AllBrTot;
  Session.DeclarationsCount.Covered := AllDeclCov;
  Session.DeclarationsCount.Total := AllDeclTot;
end;

type
  TCovExtraDefinesProvider = class
  private
    FOldHandler: TOnGetInitValues;
    FDefines: TStringArray;
    FEval: TExpressionEvaluator;
  public
    constructor Create(OldHandler: TOnGetInitValues; const ExtraDefines: array of string);
    destructor Destroy; override;
    function GetInitValues(Scanner: TLinkScanner; Code: TSourceLog; out ChangeStep: Integer): TExpressionEvaluator;
  end;

constructor TCovExtraDefinesProvider.Create(OldHandler: TOnGetInitValues; const ExtraDefines: array of string);
var
  I: Integer;
begin
  inherited Create;
  FOldHandler := OldHandler;
  FEval := TExpressionEvaluator.Create;
  SetLength(FDefines, Length(ExtraDefines));
  for I := 0 to High(ExtraDefines) do
    FDefines[I] := ExtraDefines[I];
end;

destructor TCovExtraDefinesProvider.Destroy;
begin
  FEval.Free;
  inherited Destroy;
end;

function TCovExtraDefinesProvider.GetInitValues(Scanner: TLinkScanner; Code: TSourceLog;
  out ChangeStep: Integer): TExpressionEvaluator;
var
  Base: TExpressionEvaluator;
  BaseStep, I, EqPos: Integer;
  Entry, DefName, DefVal: string;
begin
  Base := nil;
  BaseStep := 0;
  if Assigned(FOldHandler) then
    Base := FOldHandler(Scanner, Code, BaseStep);
  FEval.Clear;
  if Base <> nil then
    FEval.Assign(Base);
  for I := 0 to High(FDefines) do
  begin
    Entry := Trim(FDefines[I]);
    if Entry = '' then
      Continue;
    EqPos := Pos('=', Entry);
    if EqPos > 1 then
    begin
      DefName := Trim(Copy(Entry, 1, EqPos - 1));
      DefVal := Copy(Entry, EqPos + 1, MaxInt);
    end
    else
    begin
      DefName := Entry;
      DefVal := '1';
    end;
    if DefName <> '' then
      FEval.Variables[DefName] := DefVal;
  end;
  ChangeStep := BaseStep xor $3C3C3C3C;
  Result := FEval;
end;

procedure InstrumentPascalUnitSource(const FilePath, Source: string;
  const ExtraDefines: array of string; var NextProbeId: Integer;
  out FileReport: TCoverageFileReport; out InstrumentedSource: string; out Modified: Boolean);
var
  SymbolIndex: TNikSymbolIndex;
  Context: TNikWorkspaceContext;
  Buf: TCodeBuffer;
  Tool: TCodeTool;
  Scanner: TLinkScanner;
  OldHandler: TOnGetInitValues;
  Provider: TCovExtraDefinesProvider;
begin
  Context := Default(TNikWorkspaceContext);
  SymbolIndex := TNikSymbolIndex.Create;
  try
    SymbolIndex.ConfigureWorkspace(Context, False, ExtractFileDir(ExpandFileName(FilePath)), False);
    Buf := CodeToolBoss.CreateFile(ExpandFileName(FilePath));
    if Buf = nil then
    begin
      FileReport := Default(TCoverageFileReport);
      InstrumentedSource := Source;
      Modified := False;
      Exit;
    end;
    Buf.Source := Source;
    Tool := nil;
    Provider := nil;
    Scanner := nil;
    OldHandler := nil;
    try
      if (Length(ExtraDefines) > 0) and CodeToolBoss.InitCurCodeTool(Buf) and
         (CodeToolBoss.CurCodeTool <> nil) and (CodeToolBoss.CurCodeTool.Scanner <> nil) then
      begin
        Scanner := CodeToolBoss.CurCodeTool.Scanner;
        OldHandler := Scanner.OnGetInitValues;
        Provider := TCovExtraDefinesProvider.Create(OldHandler, ExtraDefines);
        Scanner.OnGetInitValues := @Provider.GetInitValues;
        Scanner.Clear;
        Scanner.ScannedRange := lsrNone;
      end;
      CodeToolBoss.Explore(Buf, Tool, False, False);
      InstrumentUnitBuffer(Tool, Buf, ExpandFileName(FilePath), NextProbeId,
        FileReport, InstrumentedSource, Modified);
    finally
      if Scanner <> nil then
      begin
        Scanner.OnGetInitValues := OldHandler;
        Scanner.Clear;
        Scanner.ScannedRange := lsrNone;
      end;
      Provider.Free;
    end;
  finally
    SymbolIndex.Free;
  end;
end;

procedure WriteFileIfChanged(const TargetPath, Content: string);
var
  Existing: string;
begin
  EnsureDirExists(ExtractFileDir(TargetPath));
  if FileExists(TargetPath) then
  begin
    try
      Existing := ReadFileTextUtf8(TargetPath);
    except
      Existing := '';
    end;
    if Existing = Content then
      Exit;
  end;
  WriteFileTextUtf8(TargetPath, Content);
end;

function IsSidecarResourceExtension(const FileName: string): Boolean;
var
  Ext: string;
begin
  Ext := LowerCase(ExtractFileExt(FileName));
  Result := (Ext = '.res') or (Ext = '.rc') or (Ext = '.lfm') or
            (Ext = '.dfm') or (Ext = '.lrs') or (Ext = '.or');
end;

procedure CopyBinaryFileIfChanged(const SourcePath, TargetPath: string);
var
  SrcAge, DstAge: LongInt;
  SrcStream, DstStream: TFileStream;
begin
  EnsureDirExists(ExtractFileDir(TargetPath));
  SrcAge := FileAge(SourcePath);
  if FileExists(TargetPath) then
  begin
    DstAge := FileAge(TargetPath);
    if (SrcAge <> -1) and (SrcAge = DstAge) and
       (GetFileSizeSafe(SourcePath) = GetFileSizeSafe(TargetPath)) then
      Exit;
  end;
  SrcStream := TFileStream.Create(SourcePath, fmOpenRead or fmShareDenyNone);
  try
    DstStream := TFileStream.Create(TargetPath, fmCreate);
    try
      if SrcStream.Size > 0 then
        DstStream.CopyFrom(SrcStream, SrcStream.Size);
    finally
      DstStream.Free;
    end;
  finally
    SrcStream.Free;
  end;
  if SrcAge <> -1 then
    FileSetDate(TargetPath, SrcAge);
end;

procedure SyncSidecarResourceFiles(const SourceDir, BucketDir: string);
var
  SR: TSearchRec;
begin
  if not DirectoryExists(SourceDir) then
    Exit;
  if FindFirst(JoinPath(SourceDir, '*'), faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Attr and faDirectory) <> 0 then
        Continue;
      if IsSidecarResourceExtension(SR.Name) then
        CopyBinaryFileIfChanged(JoinPath(SourceDir, SR.Name), JoinPath(BucketDir, SR.Name));
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
end;

procedure PrepareProjectCoverageSession(const Compiler: TInstalledCompiler;
  const SlotPaths: TCacheSlotPaths; const BaseManifest, TestManifest: TResolvedManifest;
  out Session: TCoverageSession);
var
  Candidates: TStringArray;
  SymbolIndex: TNikSymbolIndex;
  Context: TNikWorkspaceContext;
  Buf: TCodeBuffer;
  Tool: TCodeTool;
  I, NextProbeId, DirIndex: Integer;
  DirBuckets: TStringArray;
  OrigDir, BucketDir, OverlayFile, Instrumented: string;
  FileRep: TCoverageFileReport;
  Modified: Boolean;
  EmptyHits: TCovInt64Array;
  EmptyTests: TRawTestHitsArray;

  function FindOrAddBucket(const SourceDir: string): string;
  var
    K: Integer;
  begin
    for K := 0 to High(DirBuckets) do
      if SameExpandedPath(DirBuckets[K], SourceDir) then
        Exit(JoinPath(SlotPaths.OverlayDir, 'u' + IntToStr(K)));
    DirIndex := Length(DirBuckets);
    SetLength(DirBuckets, DirIndex + 1);
    DirBuckets[DirIndex] := SourceDir;
    Result := JoinPath(SlotPaths.OverlayDir, 'u' + IntToStr(DirIndex));
    SyncSidecarResourceFiles(SourceDir, Result);
  end;

begin
  Session := Default(TCoverageSession);
  Session.Enabled := True;
  Candidates := DiscoverCoverableUnitFiles(BaseManifest.ProjectDir, BaseManifest.Entry, BaseManifest.UnitPaths);
  if Length(Candidates) = 0 then
    Exit;

  Context := Default(TNikWorkspaceContext);
  Context.HasManifest := True;
  Context.ManifestPath := TestManifest.ManifestPath;
  Context.ProjectDir := TestManifest.ProjectDir;
  Context.ProfileName := TestManifest.ProfileName;
  Context.ManifestKind := TestManifest.Kind;
  Context.HostSdk := Compiler;
  Context.Target := Compiler.HostPlatform;
  Context.CacheSlot := SlotPaths;
  Context.CacheDir := SlotPaths.UnitsDir;
  Context.CompileSpec.CompilerBinary := Compiler.ResolvePaths.PpcBinary;
  Context.CompileSpec.Build.Mode := TestManifest.Build.Mode;
  Context.CompileSpec.Build.ModeSwitches := Copy(TestManifest.Build.ModeSwitches);
  Context.CompileSpec.Build.Defines := Copy(TestManifest.Build.Defines);
  Context.CompileSpec.Build.Undefines := Copy(TestManifest.Build.Undefines);
  SetLength(Context.CompileSpec.UnitPaths, Length(TestManifest.UnitPaths));
  for I := 0 to High(TestManifest.UnitPaths) do
    Context.CompileSpec.UnitPaths[I] := ResolveRelativePath(TestManifest.ProjectDir, TestManifest.UnitPaths[I]);
  SetLength(Context.CompileSpec.IncludePaths, Length(TestManifest.IncludePaths));
  for I := 0 to High(TestManifest.IncludePaths) do
    Context.CompileSpec.IncludePaths[I] := ResolveRelativePath(TestManifest.ProjectDir, TestManifest.IncludePaths[I]);

  DirBuckets := nil;
  NextProbeId := 0;
  SymbolIndex := TNikSymbolIndex.Create;
  try
    SymbolIndex.ConfigureWorkspace(Context, True, TestManifest.ProjectDir, False);
    for I := 0 to High(Candidates) do
    begin
      Buf := CodeToolBoss.LoadFile(Candidates[I], True, False);
      if Buf = nil then
        Continue;
      Tool := nil;
      CodeToolBoss.Explore(Buf, Tool, False, False);
      InstrumentUnitBuffer(Tool, Buf, Candidates[I], NextProbeId, FileRep, Instrumented, Modified);
      if not Modified then
        Continue;

      OrigDir := ExtractFileDir(Candidates[I]);
      BucketDir := FindOrAddBucket(OrigDir);
      OverlayFile := JoinPath(BucketDir, ExtractFileName(Candidates[I]));
      WriteFileIfChanged(OverlayFile, Instrumented);
      FileRep.OverlayPath := OverlayFile;

      AppendUniqueDir(Session.OverlayDirs, BucketDir);
      AppendUniqueDir(Session.ExtraIncludeDirs, OrigDir);

      SetLength(Session.Files, Length(Session.Files) + 1);
      Session.Files[High(Session.Files)] := FileRep;
    end;
  finally
    SymbolIndex.Free;
  end;

  Session.TotalProbeCount := NextProbeId;
  EmptyHits := nil;
  EmptyTests := nil;
  RecomputeCoverageCounts(Session, EmptyHits, EmptyTests);
end;

procedure RemapCoverageDiagnostics(const Session: TCoverageSession;
  var Diagnostics: TCompilerDiagnosticArray);
var
  I, J: Integer;
begin
  if (not Session.Enabled) or (Length(Session.Files) = 0) then
    Exit;
  for I := 0 to High(Diagnostics) do
  begin
    if Diagnostics[I].FilePath = '' then
      Continue;
    for J := 0 to High(Session.Files) do
      if (Session.Files[J].OverlayPath <> '') and
         SameExpandedPath(Diagnostics[I].FilePath, Session.Files[J].OverlayPath) then
      begin
        Diagnostics[I].FilePath := Session.Files[J].FilePath;
        Break;
      end;
  end;
end;

function FindOrAddRawTest(var RawTests: TRawTestHitsArray; const TestId: string;
  ProbeCount: Integer): Integer;
var
  K: Integer;
begin
  for K := 0 to High(RawTests) do
    if SameText(RawTests[K].TestId, TestId) then
      Exit(K);
  Result := Length(RawTests);
  SetLength(RawTests, Result + 1);
  RawTests[Result].TestId := TestId;
  RawTests[Result].Hits := nil;
  if ProbeCount > 0 then
    SetLength(RawTests[Result].Hits, ProbeCount);
end;

procedure ApplyCoverageDataText(var Session: TCoverageSession; const RawText: string);
var
  Lines: TStringList;
  TotalHits: TCovInt64Array;
  RawTests: TRawTestHitsArray;
  ActiveTestIdx, I, Sp1, Sp2, ProbeId, Code1, Code2: Integer;
  LineText, KindWord, Rest, IdPart, CountPart: string;
  CountVal: Int64;
begin
  TotalHits := nil;
  RawTests := nil;
  if Session.TotalProbeCount > 0 then
    SetLength(TotalHits, Session.TotalProbeCount);

  ActiveTestIdx := -1;
  Lines := TStringList.Create;
  try
    Lines.Text := RawText;
    for I := 0 to Lines.Count - 1 do
    begin
      LineText := Trim(Lines[I]);
      if LineText = '' then
        Continue;
      Sp1 := Pos(' ', LineText);
      if Sp1 > 0 then
      begin
        KindWord := Copy(LineText, 1, Sp1 - 1);
        Rest := Trim(Copy(LineText, Sp1 + 1, Length(LineText) - Sp1));
      end
      else
      begin
        KindWord := LineText;
        Rest := '';
      end;

      if KindWord = 'TOTAL' then
      begin
        Sp2 := Pos(' ', Rest);
        if Sp2 > 0 then
        begin
          IdPart := Copy(Rest, 1, Sp2 - 1);
          CountPart := Trim(Copy(Rest, Sp2 + 1, Length(Rest) - Sp2));
          Val(IdPart, ProbeId, Code1);
          Val(CountPart, CountVal, Code2);
          if (Code1 = 0) and (Code2 = 0) and (ProbeId >= 0) and (ProbeId < Length(TotalHits)) then
            Inc(TotalHits[ProbeId], CountVal);
        end;
      end
      else if KindWord = 'TEST' then
      begin
        if Rest <> '' then
          ActiveTestIdx := FindOrAddRawTest(RawTests, Rest, Session.TotalProbeCount)
        else
          ActiveTestIdx := -1;
      end
      else if KindWord = 'HIT' then
      begin
        if ActiveTestIdx >= 0 then
        begin
          Sp2 := Pos(' ', Rest);
          if Sp2 > 0 then
          begin
            IdPart := Copy(Rest, 1, Sp2 - 1);
            CountPart := Trim(Copy(Rest, Sp2 + 1, Length(Rest) - Sp2));
            Val(IdPart, ProbeId, Code1);
            Val(CountPart, CountVal, Code2);
            if (Code1 = 0) and (Code2 = 0) and (ProbeId >= 0) and
               (ProbeId < Length(RawTests[ActiveTestIdx].Hits)) then
              Inc(RawTests[ActiveTestIdx].Hits[ProbeId], CountVal);
          end;
        end;
      end
      else if KindWord = 'ENDTEST' then
        ActiveTestIdx := -1;
    end;
  finally
    Lines.Free;
  end;

  RecomputeCoverageCounts(Session, TotalHits, RawTests);
end;

procedure ApplyCoverageDataFile(var Session: TCoverageSession; const DataFilePath: string);
begin
  if (DataFilePath <> '') and FileExists(DataFilePath) then
    ApplyCoverageDataText(Session, ReadFileTextUtf8(DataFilePath));
end;

function CountPairToJson(const Pair: TCoverageCountPair): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('covered', Pair.Covered);
  Result.Add('total', Pair.Total);
end;

function CoverageSessionToJson(const Session: TCoverageSession): TJSONObject;
var
  FilesArr, StmtsArr, BrArr, DeclsArr, PerTestArr, PairsArr, TriplesArr, PairTuple, TripleTuple: TJSONArray;
  FileObj, DetailsObj, StmtObj, BrObj, DeclObj, PerTestObj: TJSONObject;
  FI, SI, BI, DI, TI, PI: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('statements', CountPairToJson(Session.StatementsCount));
  if Session.BranchesCount.Total > 0 then
    Result.Add('branches', CountPairToJson(Session.BranchesCount));
  if Session.DeclarationsCount.Total > 0 then
    Result.Add('declarations', CountPairToJson(Session.DeclarationsCount));
  if Session.LcovPath <> '' then
    Result.Add('lcovPath', Session.LcovPath);

  FilesArr := TJSONArray.Create;
  for FI := 0 to High(Session.Files) do
  begin
    FileObj := TJSONObject.Create;
    FileObj.Add('file', Session.Files[FI].FilePath);
    FileObj.Add('unit', Session.Files[FI].UnitName);
    FileObj.Add('statements', CountPairToJson(Session.Files[FI].StatementsCount));
    if Session.Files[FI].BranchesCount.Total > 0 then
      FileObj.Add('branches', CountPairToJson(Session.Files[FI].BranchesCount));
    if Session.Files[FI].DeclarationsCount.Total > 0 then
      FileObj.Add('declarations', CountPairToJson(Session.Files[FI].DeclarationsCount));

    DetailsObj := TJSONObject.Create;
    StmtsArr := TJSONArray.Create;
    for SI := 0 to High(Session.Files[FI].Statements) do
    begin
      StmtObj := TJSONObject.Create;
      StmtObj.Add('line', Session.Files[FI].Statements[SI].Line);
      StmtObj.Add('column', Session.Files[FI].Statements[SI].Column);
      StmtObj.Add('endLine', Session.Files[FI].Statements[SI].EndLine);
      StmtObj.Add('endColumn', Session.Files[FI].Statements[SI].EndColumn);
      StmtObj.Add('count', Session.Files[FI].Statements[SI].Count);
      if Length(Session.Files[FI].Statements[SI].Branches) > 0 then
      begin
        BrArr := TJSONArray.Create;
        for BI := 0 to High(Session.Files[FI].Statements[SI].Branches) do
        begin
          BrObj := TJSONObject.Create;
          BrObj.Add('line', Session.Files[FI].Statements[SI].Branches[BI].Line);
          BrObj.Add('column', Session.Files[FI].Statements[SI].Branches[BI].Column);
          BrObj.Add('endLine', Session.Files[FI].Statements[SI].Branches[BI].EndLine);
          BrObj.Add('endColumn', Session.Files[FI].Statements[SI].Branches[BI].EndColumn);
          if Session.Files[FI].Statements[SI].Branches[BI].LabelText <> '' then
            BrObj.Add('label', Session.Files[FI].Statements[SI].Branches[BI].LabelText);
          BrObj.Add('count', Session.Files[FI].Statements[SI].Branches[BI].Count);
          BrArr.Add(BrObj);
        end;
        StmtObj.Add('branches', BrArr);
      end;
      StmtsArr.Add(StmtObj);
    end;
    DetailsObj.Add('statements', StmtsArr);

    if Length(Session.Files[FI].Declarations) > 0 then
    begin
      DeclsArr := TJSONArray.Create;
      for DI := 0 to High(Session.Files[FI].Declarations) do
      begin
        DeclObj := TJSONObject.Create;
        DeclObj.Add('name', Session.Files[FI].Declarations[DI].Name);
        DeclObj.Add('line', Session.Files[FI].Declarations[DI].Line);
        DeclObj.Add('column', Session.Files[FI].Declarations[DI].Column);
        DeclObj.Add('endLine', Session.Files[FI].Declarations[DI].EndLine);
        DeclObj.Add('endColumn', Session.Files[FI].Declarations[DI].EndColumn);
        DeclObj.Add('count', Session.Files[FI].Declarations[DI].Count);
        DeclsArr.Add(DeclObj);
      end;
      DetailsObj.Add('declarations', DeclsArr);
    end;
    FileObj.Add('details', DetailsObj);

    if Length(Session.Files[FI].PerTest) > 0 then
    begin
      PerTestArr := TJSONArray.Create;
      for TI := 0 to High(Session.Files[FI].PerTest) do
      begin
        PerTestObj := TJSONObject.Create;
        PerTestObj.Add('testId', Session.Files[FI].PerTest[TI].TestId);
        if Length(Session.Files[FI].PerTest[TI].Statements) > 0 then
        begin
          PairsArr := TJSONArray.Create;
          for PI := 0 to High(Session.Files[FI].PerTest[TI].Statements) do
          begin
            PairTuple := TJSONArray.Create;
            PairTuple.Add(Session.Files[FI].PerTest[TI].Statements[PI].Index);
            PairTuple.Add(Session.Files[FI].PerTest[TI].Statements[PI].Count);
            PairsArr.Add(PairTuple);
          end;
          PerTestObj.Add('statements', PairsArr);
        end;
        if Length(Session.Files[FI].PerTest[TI].Declarations) > 0 then
        begin
          PairsArr := TJSONArray.Create;
          for PI := 0 to High(Session.Files[FI].PerTest[TI].Declarations) do
          begin
            PairTuple := TJSONArray.Create;
            PairTuple.Add(Session.Files[FI].PerTest[TI].Declarations[PI].Index);
            PairTuple.Add(Session.Files[FI].PerTest[TI].Declarations[PI].Count);
            PairsArr.Add(PairTuple);
          end;
          PerTestObj.Add('declarations', PairsArr);
        end;
        if Length(Session.Files[FI].PerTest[TI].Branches) > 0 then
        begin
          TriplesArr := TJSONArray.Create;
          for PI := 0 to High(Session.Files[FI].PerTest[TI].Branches) do
          begin
            TripleTuple := TJSONArray.Create;
            TripleTuple.Add(Session.Files[FI].PerTest[TI].Branches[PI].StmtIndex);
            TripleTuple.Add(Session.Files[FI].PerTest[TI].Branches[PI].BranchIndex);
            TripleTuple.Add(Session.Files[FI].PerTest[TI].Branches[PI].Count);
            TriplesArr.Add(TripleTuple);
          end;
          PerTestObj.Add('branches', TriplesArr);
        end;
        PerTestArr.Add(PerTestObj);
      end;
      FileObj.Add('perTest', PerTestArr);
    end;

    FilesArr.Add(FileObj);
  end;
  Result.Add('files', FilesArr);
end;

function BuildCoverageLcov(const Session: TCoverageSession): string;
var
  SB: TStringList;
  FI, DI, SI, BI, MaxLine, L, LF, LH: Integer;
  LineCounts: TCovInt64Array;
  LineSeen: TCovBoolArray;
begin
  SB := TStringList.Create;
  try
    SB.Add('TN:');
    for FI := 0 to High(Session.Files) do
    begin
      SB.Add('SF:' + StringReplace(Session.Files[FI].FilePath, '\', '/', [rfReplaceAll]));
      for DI := 0 to High(Session.Files[FI].Declarations) do
        SB.Add(Format('FN:%d,%s', [Session.Files[FI].Declarations[DI].Line,
          Session.Files[FI].Declarations[DI].Name]));
      for DI := 0 to High(Session.Files[FI].Declarations) do
        SB.Add(Format('FNDA:%d,%s', [Session.Files[FI].Declarations[DI].Count,
          Session.Files[FI].Declarations[DI].Name]));
      SB.Add(Format('FNF:%d', [Session.Files[FI].DeclarationsCount.Total]));
      SB.Add(Format('FNH:%d', [Session.Files[FI].DeclarationsCount.Covered]));

      for SI := 0 to High(Session.Files[FI].Statements) do
        for BI := 0 to High(Session.Files[FI].Statements[SI].Branches) do
          SB.Add(Format('BRDA:%d,%d,%d,%d', [
            Session.Files[FI].Statements[SI].Line,
            SI,
            BI,
            Session.Files[FI].Statements[SI].Branches[BI].Count]));
      SB.Add(Format('BRF:%d', [Session.Files[FI].BranchesCount.Total]));
      SB.Add(Format('BRH:%d', [Session.Files[FI].BranchesCount.Covered]));

      MaxLine := 0;
      for SI := 0 to High(Session.Files[FI].Statements) do
        if Session.Files[FI].Statements[SI].Line > MaxLine then
          MaxLine := Session.Files[FI].Statements[SI].Line;
      LineCounts := nil;
      LineSeen := nil;
      if MaxLine > 0 then
      begin
        SetLength(LineCounts, MaxLine + 1);
        SetLength(LineSeen, MaxLine + 1);
        for SI := 0 to High(Session.Files[FI].Statements) do
        begin
          L := Session.Files[FI].Statements[SI].Line;
          if L > 0 then
          begin
            if (not LineSeen[L]) or (Session.Files[FI].Statements[SI].Count > LineCounts[L]) then
              LineCounts[L] := Session.Files[FI].Statements[SI].Count;
            LineSeen[L] := True;
          end;
        end;
      end;

      LF := 0;
      LH := 0;
      for L := 1 to MaxLine do
        if LineSeen[L] then
        begin
          Inc(LF);
          if LineCounts[L] > 0 then
            Inc(LH);
          SB.Add(Format('DA:%d,%d', [L, LineCounts[L]]));
        end;
      SB.Add(Format('LF:%d', [LF]));
      SB.Add(Format('LH:%d', [LH]));
      SB.Add('end_of_record');
    end;
    Result := SB.Text;
  finally
    SB.Free;
  end;
end;

procedure WriteCoverageLcovFile(const Session: TCoverageSession; const LcovPath: string);
var
  FullPath: string;
begin
  if Trim(LcovPath) = '' then
    Exit;
  FullPath := ExpandFileName(NormalizeNativeSeparators(Trim(LcovPath)));
  EnsureDirExists(ExtractFileDir(FullPath));
  WriteFileTextUtf8(FullPath, BuildCoverageLcov(Session));
end;

function FormatPct(const Pair: TCoverageCountPair): string;
var
  Pct: Double;
  Fmt: TFormatSettings;
begin
  if Pair.Total <= 0 then
    Exit('100.0% (0/0)');
  Fmt := DefaultFormatSettings;
  Fmt.DecimalSeparator := '.';
  Pct := (100.0 * Pair.Covered) / Pair.Total;
  Result := FormatFloat('0.0', Pct, Fmt) + Format('%% (%d/%d)', [Pair.Covered, Pair.Total]);
end;

function FormatCoverageSummaryLine(const Session: TCoverageSession): string;
begin
  Result := 'Coverage: statements ' + FormatPct(Session.StatementsCount);
  if Session.BranchesCount.Total > 0 then
    Result := Result + ', branches ' + FormatPct(Session.BranchesCount);
  if Session.DeclarationsCount.Total > 0 then
    Result := Result + ', declarations ' + FormatPct(Session.DeclarationsCount);
  Result := Result + Format(' across %d unit(s)', [Length(Session.Files)]);
end;

end.
