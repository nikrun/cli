unit nik.test.coverage;

{ Source-level code coverage of 'nik test --coverage': finds the units of the project that can be covered,
  writes instrumented copies of them (nik.test.coverage.instrument) into the overlay directory of the
  cli-test-cov cache slot, and leads the compiler's messages back to the project files. The reports are in
  nik.test.coverage.report. }

interface

uses
  SysUtils, nik.types, nik.sdk.component.compiler, nik.cache, nik.manifest.types, nik.compiler.diag,
  nik.test.coverage.types;

{ True for test support units (*_testkit.pas, *.testkit.pas, *_testkit.pp, *.testkit.pp). }
function IsTestSupportUnitFileName(const FileName: string): Boolean;

{ Discovers non-test, non-testkit Pascal unit candidates inside the project's base unit roots. }
function DiscoverCoverableUnitFiles(const ProjectDir, BaseEntry: string;
  const BaseUnitPaths: TStringArray): TStringArray;

{ Materializes instrumented copies of the project's coverable units into SlotPaths.OverlayDir and
  populates Session with probe metadata, OverlayDirs and ExtraIncludeDirs. }
procedure PrepareProjectCoverageSession(const Compiler: TInstalledCompiler;
  const SlotPaths: TCacheSlotPaths; const BaseManifest, TestManifest: TResolvedManifest;
  out Session: TCoverageSession);

{ Maps any compiler diagnostics pointing into SlotPaths.OverlayDir back to the real project files. }
procedure RemapCoverageDiagnostics(const Session: TCoverageSession;
  var Diagnostics: TCompilerDiagnosticArray);

implementation

uses
  Classes, CodeCache, CodeToolManager,
  nik.paths, nik.fs, nik.test.discovery, nik.lsp.workspace, nik.lsp.index,
  nik.test.coverage.instrument, nik.test.coverage.report;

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
  I, DirIndex: Integer;
  DirBuckets: TStringArray;
  OrigDir, BucketDir, OverlayFile, Instrumented: string;
  FileRep: TCoverageFileReport;
  Instrumenter: TCoverageInstrumenter;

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
  Instrumenter := nil;
  SymbolIndex := TNikSymbolIndex.Create;
  try
    Instrumenter := TCoverageInstrumenter.Create(0);
    SymbolIndex.ConfigureWorkspace(Context, True, TestManifest.ProjectDir, False);
    for I := 0 to High(Candidates) do
    begin
      Buf := CodeToolBoss.LoadFile(Candidates[I], True, False);
      if Buf = nil then
        Continue;
      Tool := nil;
      CodeToolBoss.Explore(Buf, Tool, False, False);
      if not Instrumenter.Instrument(Tool, Buf, Candidates[I], FileRep, Instrumented) then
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
    Session.TotalProbeCount := Instrumenter.NextProbe;
  finally
    Instrumenter.Free;
    SymbolIndex.Free;
  end;
  // The totals without any hits, for a run whose data never arrives
  ApplyCoverageDataText(Session, '');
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

end.
