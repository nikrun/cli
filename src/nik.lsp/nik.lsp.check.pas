unit nik.lsp.check;

{ The compiler checks of the language server: the unsaved text of an open document or the whole project, compiled
  without output in the background, and the diagnostics the compiler printed. }

interface

uses
  SysUtils, Classes,
  nik.types, nik.process.fpc, nik.lsp.workspace, nik.lsp.overlay, nik.lsp.diagnostics,
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.lsp.documents;

type
  { What the project check compiles: the entry, or the generated test runner of a package. }
  TNikProjectCheckTarget = record
    EntryPath: string;
    // Search directories beyond those of the context (the test units and the runner of a package)
    ExtraUnitDirs: TStringArray;
  end;

const
  { Owner key of the project check's diagnostics; no document URI can take this form. }
  LspProjectCheckOwnerKey = 'nik:project-check';

type
  { One run of the compiler of a check, and all that is needed to start it again. }
  TNikCheckRun = record
    CompilerBinary: string;
    CompilerBinDir: string;
    WorkDir: string;
    Args: TStringArray;
    // Where the compiler keeps the compiled units; '' without a second run after a crash
    UnitsDir: string;
    function Start: TFpcAsyncRun;
  end;

  { Non-blocking child ppc* -Cn semantic/syntax checker with unsaved editor buffer overlay. When the compiler
    crashes on units compiled earlier, they are deleted and it runs once more (PollFinished). }
  TNikAsyncCompilerCheck = class
  private
    FRun: TFpcAsyncRun;
    FProjectDir: string;
    FOwnerKey: string;
    FOwnerUri: string;
    FOwnerFilePath: string;
    FOverlay: TNikOverlay;
    FLongStrings: Boolean;
    FCheckRun: TNikCheckRun;
    FMayRunAgain: Boolean;
    FCrashMessage: string;
    function RunAgainAfterCrash: Boolean;
    function MapOverlayPathToRealPath(const ADiagFilePath: string; out AClientUri: string): string;
    procedure AddModeWithoutLongStrings(var Buckets: TNikFileDiagnosticsArray);
  public
    { Overlay: the copies the compiler reads. LongStrings: the project compiles with long
      strings (build.longStrings), so a mode directive that turns them off in the owner document gets a warning. }
    constructor Create(const AOwnerKey, AOwnerUri, AOwnerFilePath, AProjectDir: string;
      const Overlay: TNikOverlay; ARun: TFpcAsyncRun; LongStrings: Boolean);
    { Starts Run and checks what it prints. }
    constructor Start(const AOwnerKey, AOwnerUri, AOwnerFilePath, AProjectDir: string;
      const Overlay: TNikOverlay; const Run: TNikCheckRun; LongStrings: Boolean);
    destructor Destroy; override;

    { Drains pipe output without blocking; returns True once child compiler has exited. After a crash on units
      compiled earlier it starts the compiler once more and returns False. }
    function PollFinished: Boolean;
    { Terminates an obsolete in-flight compiler check immediately. }
    procedure Abort;
    { Parses compiler output and maps diagnostics back to real files & open client URIs. With
      IncludeCompiledFiles every file the compiler compiled has an entry, also one without diagnostics. }
    function CollectDiagnostics(ADocStore: TLspDocumentStore;
      IncludeCompiledFiles: Boolean = False): TNikFileDiagnosticsArray;

    property OwnerKey: string read FOwnerKey;
    property OwnerUri: string read FOwnerUri;
    property OwnerFilePath: string read FOwnerFilePath;
    { What the compiler said when the finished check ended by a crash of the compiler, not by an error of the
      source; '' otherwise. }
    property CrashMessage: string read FCrashMessage;
  end;

{ Starts the check of the file AActiveFilePath (owner AOwnerUri) with the unsaved text of the documents of
  ADocStore; for a file the compiler does not take on its own (an include file) the entry is checked. nil when
  no compiler is installed or there is no file to check. }
function StartAsyncLspCompilerCheck(const AContext: TNikWorkspaceContext;
  const AOwnerUri, AActiveFilePath: string;
  ADocStore: TLspDocumentStore): TNikAsyncCompilerCheck;

{ Compiler arguments that check TargetFile (an open document's overlay copy or a file on disk) whose
  original is CheckedOrigPath: the arguments of the build with TargetFile as entry. The checked file's
  directory comes first, as the build puts the entry's directory first; a search directory that holds open
  documents is preceded by their overlay directory, other overlay directories are not searched. }
function BuildLspCheckArgs(const AContext: TNikWorkspaceContext; const TargetFile, CheckedOrigPath: string;
  const Overlay: TNikOverlay): TStringArray;

{ What the project check of Context compiles: the entry of 'nik build', or for a package the test runner of
  'nik test', generated next to the cache of the check (never into the runner directory of 'nik test') and
  without the Windows resource, which only a linked runner needs. False with Reason when there is nothing to
  compile (no entry, a package without tests, or test units 'nik test' rejects). }
function ResolveLspProjectCheckTarget(const Context: TNikWorkspaceContext;
  out Target: TNikProjectCheckTarget; out Reason: string): Boolean;

{ Compiler arguments of the project check: those of the check of Target's entry (the open buffer of the entry
  when it is open), with Target's extra search directories. }
function BuildLspProjectCheckArgs(const Context: TNikWorkspaceContext; const Target: TNikProjectCheckTarget;
  const Overlay: TNikOverlay): TStringArray;

{ Starts the project check of Context (owner LspProjectCheckOwnerKey); nil with Reason when there is nothing
  to compile. FreshCache empties its unit directory first, so that every unit is compiled and reported once;
  units compiled before this server started have no diagnostics in its store. }
function StartAsyncLspProjectCheck(const Context: TNikWorkspaceContext; DocStore: TLspDocumentStore;
  FreshCache: Boolean; out Reason: string): TNikAsyncCompilerCheck;

implementation

uses
  nik.platform, nik.paths, nik.fs, nik.compiler, nik.compiler.types, nik.compiler.args, nik.compiler.diag,
  nik.manifest.kind, nik.test.discovery, nik.test.runner, nik.lsp.directives, nik.protocol.rpc.uri,
  nik.protocol.rpc.utf16;

{$push}{$warn 6018 off}
function MapSeverity(ASev: TDiagSeverity): TLspDiagnosticSeverity;
begin
  case ASev of
    dsFatal, dsError: Result := ldsError;
    dsWarning:        Result := ldsWarning;
    dsNote:           Result := ldsInformation;
    dsHint:           Result := ldsHint;
  else
    raise ENikError.CreateFmt('Unexpected TDiagSeverity ordinal: %d', [Ord(ASev)]);
  end;
end;
{$pop}

function IsIdentOrTokenByte(ACh: Char): Boolean; inline;
begin
  Result :=
    ((ACh >= 'A') and (ACh <= 'Z')) or
    ((ACh >= 'a') and (ACh <= 'z')) or
    ((ACh >= '0') and (ACh <= '9')) or
    (ACh = '_') or (ACh = '&') or (ACh = '$');
end;

function ComputeTokenEndByte(const ALineStr: string; ACol1Byte: Integer): Integer;
var
  Len, B: Integer;
begin
  Len := Length(ALineStr);
  if (ACol1Byte < 1) or (ACol1Byte > Len) then
    Exit(ACol1Byte + 1);

  B := ACol1Byte;
  if IsIdentOrTokenByte(ALineStr[B]) then
  begin
    while (B <= Len) and IsIdentOrTokenByte(ALineStr[B]) do
      Inc(B);
    Exit(B);
  end;

  // Highlight non-whitespace operator/punctuation run or fallback to 1 char
  if not (ALineStr[B] in [' ', #9]) then
  begin
    Inc(B);
    Exit(B);
  end;

  Result := Len + 1;
end;

{ TNikCheckRun }

function TNikCheckRun.Start: TFpcAsyncRun;
var
  Fpc: TFpcClient;
begin
  Fpc := TFpcClient.Create(CompilerBinary, CompilerBinDir);
  try
    Result := Fpc.StartCheck(WorkDir, Args);
  finally
    Fpc.Free;
  end;
end;

{ TNikAsyncCompilerCheck }

constructor TNikAsyncCompilerCheck.Create(const AOwnerKey, AOwnerUri, AOwnerFilePath, AProjectDir: string;
  const Overlay: TNikOverlay; ARun: TFpcAsyncRun; LongStrings: Boolean);
begin
  inherited Create;
  FOwnerKey := AOwnerKey;
  FOwnerUri := AOwnerUri;
  FOwnerFilePath := AOwnerFilePath;
  FProjectDir := AProjectDir;
  FOverlay := Overlay;
  FRun := ARun;
  FLongStrings := LongStrings;
end;

constructor TNikAsyncCompilerCheck.Start(const AOwnerKey, AOwnerUri, AOwnerFilePath, AProjectDir: string;
  const Overlay: TNikOverlay; const Run: TNikCheckRun; LongStrings: Boolean);
begin
  Create(AOwnerKey, AOwnerUri, AOwnerFilePath, AProjectDir, Overlay, nil, LongStrings);
  FCheckRun := Run;
  // Asked before the run: a crashed one leaves units of its own
  FMayRunAgain := HasCompiledUnits(Run.UnitsDir);
  FRun := Run.Start;
end;

procedure TNikAsyncCompilerCheck.AddModeWithoutLongStrings(var Buckets: TNikFileDiagnosticsArray);
var
  Idx, StartByte, EndByte: Integer;
  Doc: TLspDocument;
  D: TLspDiagnostic;
begin
  if (not FLongStrings) or (FOwnerUri = '') then
    Exit;
  Idx := FOverlay.IndexOfUri(FOwnerUri);
  if Idx < 0 then
    Exit;
  D := Default(TLspDiagnostic);
  // The text the compiler read, as the positions of its own diagnostics
  Doc := TLspDocument.Create(FOwnerUri, 'objectpascal', 0, StripUtf8Bom(FOverlay.Files[Idx].Text));
  try
    if not TryFindModeWithoutLongStrings(Doc.Text, StartByte, EndByte) then
      Exit;
    D.Range := TLspRange.Create(Doc.ByteIndexToPosition(StartByte), Doc.ByteIndexToPosition(EndByte));
  finally
    Doc.Free;
  end;
  D.Severity := ldsWarning;
  D.Source := 'nik';
  D.Message := 'This {$mode} turns long strings off: string is a ShortString (255 characters) in this ' +
    'file, although nik.yaml sets build.longStrings. Add {$H+} after it.';
  AddFileDiagnostic(Buckets, FOwnerKey, FOwnerUri, D);
end;

destructor TNikAsyncCompilerCheck.Destroy;
begin
  Abort;
  FreeAndNil(FRun);
  inherited Destroy;
end;

function TNikAsyncCompilerCheck.PollFinished: Boolean;
begin
  if FRun = nil then
    Exit(True);
  Result := FRun.PollFinished and (not RunAgainAfterCrash);
end;

{ Called once the compiler has exited: reads whether it crashed. True when it was started again. }
function TNikAsyncCompilerCheck.RunAgainAfterCrash: Boolean;
var
  Parsed: TParsedCompilerOutput;
  Next: TFpcAsyncRun;
  I: Integer;
begin
  Result := False;
  Parsed := ParseFpcCompilerOutput(FRun.OutputText, FProjectDir);
  FCrashMessage := '';
  if not Parsed.Crashed then
    Exit;
  // The crash is the first error; 'Compilation aborted' may follow it
  I := 0;
  while not (Parsed.Diagnostics[I].Severity in [dsFatal, dsError]) do
    Inc(I);
  FCrashMessage := Parsed.Diagnostics[I].Message;
  if not FMayRunAgain then
    Exit;

  FMayRunAgain := False;
  DeleteCompiledUnits(FCheckRun.UnitsDir);
  try
    Next := FCheckRun.Start;
  except
    // The crash of the first run is what this check reports
    on E: Exception do
      Exit;
  end;
  FRun.Free;
  FRun := Next;
  FCrashMessage := '';
  Result := True;
end;

procedure TNikAsyncCompilerCheck.Abort;
begin
  FMayRunAgain := False;
  if FRun <> nil then
    FRun.Abort;
end;

function TNikAsyncCompilerCheck.MapOverlayPathToRealPath(const ADiagFilePath: string;
  out AClientUri: string): string;
var
  FileName: string;
  Idx: Integer;
begin
  AClientUri := '';
  Result := ADiagFilePath;
  if ADiagFilePath = '' then
    Exit;

  Idx := FOverlay.IndexOfCopy(ADiagFilePath);
  // Fallback when FPC omits directory paths on module-level fatal lines (e.g. bare 'OrderDomain.pas')
  if (Idx < 0) and (not FileExists(ADiagFilePath)) then
  begin
    FileName := ExtractFileName(ADiagFilePath);
    if FileName = '' then
      Exit;
    if (FOwnerFilePath <> '') and SameText(FileName, ExtractFileName(FOwnerFilePath)) then
    begin
      AClientUri := FOwnerUri;
      Exit(FOwnerFilePath);
    end;
    Idx := FOverlay.IndexOfFileName(FileName);
  end;
  if Idx >= 0 then
  begin
    AClientUri := FOverlay.Files[Idx].ClientUri;
    Result := FOverlay.Files[Idx].OrigPath;
  end;
end;

function DiagnosticTagsForFpcCode(Code: Integer): TLspDiagnosticTagSet;
begin
  case Code of
    5043, 5066, 5075, 5076:
      Result := [ldtDeprecated];
    5023, 5024, 5025, 5026, 5027, 5028, 6018:
      Result := [ldtUnnecessary];
  else
    Result := [];
  end;
end;

function TNikAsyncCompilerCheck.CollectDiagnostics(ADocStore: TLspDocumentStore;
  IncludeCompiledFiles: Boolean): TNikFileDiagnosticsArray;
var
  Buckets: TNikFileDiagnosticsArray;
  DiskFiles: TStringList; // Lines of the files as the compiler read them, read once per file; owns the lists
  RawOut, DiagUri, DiagKey, LineStr, OverlayUri: string;
  Parsed: TParsedCompilerOutput;
  I, Line0, Col1Byte, EndByte1, Col0, EndCol0: Integer;
  D: TCompilerDiagnostic;
  LspD: TLspDiagnostic;
  OpenDoc: TLspDocument;

  { The URI and key of a file the compiler names (an overlay copy stands for its original), and the open
    document of it, if any. }
  procedure ResolveFile(const CompilerPath: string; out Uri, Key, RealPath, OverlayClientUri: string;
    out Doc: TLspDocument);
  begin
    RealPath := MapOverlayPathToRealPath(CompilerPath, OverlayClientUri);
    Doc := nil;
    if ADocStore <> nil then
    begin
      if OverlayClientUri <> '' then
        Doc := ADocStore.FindDocument(OverlayClientUri);
      if Doc = nil then
        Doc := ADocStore.FindByFilePath(RealPath);
    end;
    // Always prefer the exact client-supplied URI when the document is open in the editor
    if Doc <> nil then
      Uri := Doc.Uri
    else if OverlayClientUri <> '' then
      Uri := OverlayClientUri
    else
      Uri := FilePathToUri(RealPath);
    Key := DocumentUriKey(Uri);
  end;

  { Line Line0 of a file as the compiler read it: the buffer written into its overlay when the compiler
    named an overlay copy, the file on disk otherwise. The open document may have changed since. }
  function CompilerLine(const Path, OverlayClientUri: string; out Line: string): Boolean;
  var
    Idx, CopyIdx: Integer;
    Lines: TStringList;
    Key: string;
  begin
    Line := '';
    if OverlayClientUri <> '' then
      Key := 'overlay:' + OverlayClientUri
    else
      Key := Path;
    Idx := DiskFiles.IndexOf(Key);
    if Idx < 0 then
    begin
      Lines := TStringList.Create;
      try
        if OverlayClientUri <> '' then
        begin
          CopyIdx := FOverlay.IndexOfUri(OverlayClientUri);
          if CopyIdx >= 0 then
            Lines.Text := StripUtf8Bom(FOverlay.Files[CopyIdx].Text);
        end
        else if FileExists(Path) then
          Lines.Text := StripUtf8Bom(ReadFileTextUtf8(Path));
      except
        Lines.Clear;
      end;
      Idx := DiskFiles.AddObject(Key, Lines);
    end;
    Lines := TStringList(DiskFiles.Objects[Idx]);
    Result := (Line0 >= 0) and (Line0 < Lines.Count);
    if Result then
      Line := Lines[Line0];
  end;

var
  RealPath: string;
begin
  Result := nil;
  Buckets := nil;

  RawOut := '';
  if FRun <> nil then
    RawOut := FRun.OutputText;

  Parsed := ParseFpcCompilerOutput(RawOut, FProjectDir);
  DiskFiles := TStringList.Create;
  try
    DiskFiles.OwnsObjects := True;
    for I := 0 to High(Parsed.Diagnostics) do
    begin
      D := Parsed.Diagnostics[I];
      // ParseFpcCompilerOutput already drops the closing "There were N errors" line after real errors
      if D.FilePath = '' then
        Continue;

      ResolveFile(D.FilePath, DiagUri, DiagKey, RealPath, OverlayUri, OpenDoc);

      Line0 := D.Line - 1;
      if Line0 < 0 then
        Line0 := 0;

      Col1Byte := D.Column;
      if Col1Byte < 1 then
        Col1Byte := 1;

      // The token at the position, in the text the compiler read
      if CompilerLine(RealPath, OverlayUri, LineStr) then
      begin
        Col0 := ByteIndexToUtf16Col(LineStr, Col1Byte);
        EndByte1 := ComputeTokenEndByte(LineStr, Col1Byte);
        EndCol0 := ByteIndexToUtf16Col(LineStr, EndByte1);
        if EndCol0 <= Col0 then
          EndCol0 := Col0 + 1;
      end
      else
      begin
        Col0 := Col1Byte - 1;
        if Col0 < 0 then
          Col0 := 0;
        EndCol0 := Col0 + 1;
      end;

      LspD := Default(TLspDiagnostic);
      LspD.Range := TLspRange.SingleLine(Line0, Col0, EndCol0);
      LspD.Severity := MapSeverity(D.Severity);
      if D.Code > 0 then
      begin
        LspD.HasCode := True;
        LspD.IntCode := D.Code;
      end;
      LspD.Source := 'fpc';
      LspD.Message := D.Message;
      LspD.Tags := DiagnosticTagsForFpcCode(D.Code);

      AddFileDiagnostic(Buckets, DiagKey, DiagUri, LspD);
    end;
  finally
    DiskFiles.Free;
  end;

  if IncludeCompiledFiles then
    for I := 0 to High(Parsed.CompiledFiles) do
    begin
      ResolveFile(Parsed.CompiledFiles[I], DiagUri, DiagKey, RealPath, OverlayUri, OpenDoc);
      FindOrAddFile(Buckets, DiagKey, DiagUri);
    end;

  AddModeWithoutLongStrings(Buckets);
  Result := Buckets;
end;

{ Gets the cache of Context ready for a check and writes the unsaved text of the documents of DocStore. }
procedure PrepareCheck(const Context: TNikWorkspaceContext; DocStore: TLspDocumentStore;
  out Overlay: TNikOverlay);
begin
  EnsureDirExists(Context.CacheDir);
  Context.EnsureFreshCache;
  Overlay.Sync(Context.OverlayDir, Context.ProjectDir, DocStore);
end;

{ The compiler of Context with Args in the project directory; its units go to UnitsDir. }
function CheckRunOf(const Context: TNikWorkspaceContext; const Args: TStringArray;
  const UnitsDir: string): TNikCheckRun;
begin
  Result.CompilerBinary := Context.CompileSpec.CompilerBinary;
  Result.CompilerBinDir := Context.CompileSpec.CompilerBinDir;
  Result.WorkDir := Context.ProjectDir;
  Result.Args := Args;
  Result.UnitsDir := UnitsDir;
end;

function StartAsyncLspCompilerCheck(const AContext: TNikWorkspaceContext;
  const AOwnerUri, AActiveFilePath: string;
  ADocStore: TLspDocumentStore): TNikAsyncCompilerCheck;
var
  Overlay: TNikOverlay;
  Args: TStringArray;
  TargetFile, CheckedOrigPath, ActiveOrigPath, EffectiveOwnerUri: string;
begin
  Result := nil;
  if not AContext.HasCompiler then
    Exit;

  PrepareCheck(AContext, ADocStore, Overlay);

  TargetFile := '';
  CheckedOrigPath := '';
  ActiveOrigPath := '';
  if Trim(AActiveFilePath) <> '' then
    ActiveOrigPath := ExpandFileName(NormalizeNativeSeparators(AActiveFilePath));

  // 1. Prefer checking the active compilable Pascal unit/program (using its live overlay buffer if open)
  if (ActiveOrigPath <> '') and IsPascalSourceFile(ActiveOrigPath) then
  begin
    TargetFile := Overlay.CopyOrFile(ActiveOrigPath);
    CheckedOrigPath := ActiveOrigPath;
  end;

  // 2. Fallback to the entry (e.g. when editing an .inc include file)
  if (TargetFile = '') and (AContext.CompileSpec.EntryPath <> '') then
  begin
    TargetFile := Overlay.CopyOrFile(AContext.CompileSpec.EntryPath);
    CheckedOrigPath := AContext.CompileSpec.EntryPath;
  end;

  if TargetFile = '' then
    Exit;

  Args := BuildLspCheckArgs(AContext, TargetFile, CheckedOrigPath, Overlay);

  EffectiveOwnerUri := AOwnerUri;
  if (EffectiveOwnerUri = '') and (ActiveOrigPath <> '') then
    EffectiveOwnerUri := FilePathToUri(ActiveOrigPath);
  if EffectiveOwnerUri = '' then
    EffectiveOwnerUri := FilePathToUri(TargetFile);

  Result := TNikAsyncCompilerCheck.Start(
    DocumentUriKey(EffectiveOwnerUri), EffectiveOwnerUri, ActiveOrigPath, AContext.ProjectDir, Overlay,
    CheckRunOf(AContext, Args, AContext.CompileSpec.UnitOutputDir), AContext.CompileSpec.Build.LongStrings
  );
end;

function BuildLspCheckArgs(const AContext: TNikWorkspaceContext; const TargetFile, CheckedOrigPath: string;
  const Overlay: TNikOverlay): TStringArray;
var
  Spec: TCompileSpec;
  UnitDirs, IncludeDirs: TStringArray;
  I: Integer;
begin
  Spec := AContext.CompileSpec;
  Spec.EntryPath := TargetFile;

  UnitDirs := nil;
  IncludeDirs := nil;
  if CheckedOrigPath <> '' then
  begin
    AppendUniqueDir(UnitDirs, ExtractFileDir(CheckedOrigPath));
    // An overlay copy no longer sits next to the files it includes
    AppendUniqueDir(IncludeDirs, ExtractFileDir(CheckedOrigPath));
  end;
  for I := 0 to High(Spec.UnitPaths) do
    AppendUniqueDir(UnitDirs, Spec.UnitPaths[I]);
  for I := 0 to High(Spec.IncludePaths) do
    AppendUniqueDir(IncludeDirs, Spec.IncludePaths[I]);
  Spec.UnitPaths := Overlay.WithOverlayDirs(UnitDirs);
  Spec.IncludePaths := Overlay.WithOverlayDirs(IncludeDirs);

  Result := BuildCompilerArgs(Spec);
end;

function ResolveLspProjectCheckTarget(const Context: TNikWorkspaceContext;
  out Target: TNikProjectCheckTarget; out Reason: string): Boolean;
var
  Disc: TTestDiscoveryResult;
  RunnerDir: string;
  I: Integer;
begin
  Target := Default(TNikProjectCheckTarget);
  Reason := '';
  if ArtifactKindOf(Context.ManifestKind).ProducesBinary then
  begin
    // The resolution leaves the entry empty when nik.yaml names none or a missing file
    Target.EntryPath := Context.CompileSpec.EntryPath;
    Result := Target.EntryPath <> '';
    if not Result then
      Reason := 'nik.yaml names no existing entry to compile';
    Exit;
  end;

  // A package has no program of its own; 'nik test' compiles its test runner
  try
    Disc := DiscoverTestUnits(Context.ProjectDir, Context.TestRoots);
  except
    on E: Exception do
    begin
      Reason := E.Message;
      Exit(False);
    end;
  end;
  Result := False;
  for I := 0 to High(Disc.Units) do
    if IsLinkedTestUnit(Disc.Units[I]) then
      Result := True;
  if not Result then
  begin
    Reason := 'the package has no tests, so there is no program to compile';
    Exit;
  end;

  RunnerDir := Context.CacheSlot.RunnerDir;
  if RunnerDir = '' then
    RunnerDir := JoinPath(Context.CacheDir, 'runner');
  Target.EntryPath := WriteTestRunnerSources(RunnerDir, Disc.Units, False);
  Target.ExtraUnitDirs := TestRunnerUnitDirs(RunnerDir, Disc.Units);
end;

function BuildLspProjectCheckArgs(const Context: TNikWorkspaceContext; const Target: TNikProjectCheckTarget;
  const Overlay: TNikOverlay): TStringArray;
var
  Extended: TNikWorkspaceContext;
  TargetFile: string;
  I: Integer;
begin
  Extended := Context;
  Extended.CompileSpec.UnitOutputDir := Context.ProjectCheckCacheDir;
  Extended.CompileSpec.UnitPaths := Copy(Context.CompileSpec.UnitPaths);
  for I := 0 to High(Target.ExtraUnitDirs) do
    AppendUniqueDir(Extended.CompileSpec.UnitPaths, Target.ExtraUnitDirs[I]);
  TargetFile := Overlay.CopyOrFile(Target.EntryPath);
  if TargetFile = '' then
    TargetFile := Target.EntryPath;
  Result := BuildLspCheckArgs(Extended, TargetFile, Target.EntryPath, Overlay);
end;

function StartAsyncLspProjectCheck(const Context: TNikWorkspaceContext; DocStore: TLspDocumentStore;
  FreshCache: Boolean; out Reason: string): TNikAsyncCompilerCheck;
var
  Target: TNikProjectCheckTarget;
  Overlay: TNikOverlay;
  Args: TStringArray;
begin
  Result := nil;
  Reason := '';
  if not Context.HasCompiler then
  begin
    Reason := 'the compiler of the SDK was not found';
    Exit;
  end;
  if not ResolveLspProjectCheckTarget(Context, Target, Reason) then
    Exit;

  // The overlay of the checks of the open documents, but units of its own
  PrepareCheck(Context, DocStore, Overlay);
  if FreshCache then
    DeleteDirectoryRecursive(Context.ProjectCheckCacheDir);
  EnsureDirExists(Context.ProjectCheckCacheDir);
  Args := BuildLspProjectCheckArgs(Context, Target, Overlay);
  Result := TNikAsyncCompilerCheck.Start(LspProjectCheckOwnerKey, '', Target.EntryPath, Context.ProjectDir,
    Overlay, CheckRunOf(Context, Args, Context.ProjectCheckCacheDir), False);
end;

end.
