unit nik.lsp.check;

interface

uses
  SysUtils, Classes,
  nik.types, nik.platform, nik.fs, nik.process.fpc, nik.sdk.component.compiler, nik.cache, nik.manifest.types,
  nik.compiler.types, nik.compiler.diag, nik.pkg.types,
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.uri, nik.protocol.rpc.lsp.documents;

type
  TNikWorkspaceContext = record
    HasManifest: Boolean;
    ManifestPath: string;
    HasManifestError: Boolean;
    ManifestErrorLine: Integer; // 0-based line index
    ManifestErrorMessage: string;
    ProjectDir: string;
    ProfileName: string;
    ManifestKind: TManifestKind;
    HostSdk: TInstalledCompiler;
    Target: TPlatform;
    IsCrossBuild: Boolean;
    // The compiler invocation of 'nik build' / 'nik test' for this context as a check-only run into CacheDir
    // (built by the same code); each check sets the file it compiles and the overlay directories.
    CompileSpec: TCompileSpec;
    // Fingerprint of the compiler arguments, as 'nik build' keeps for its unit cache
    ConfigFingerprint: string;
    CacheSlot: TCacheSlotPaths;
    // Holds CacheSlot while the context lives, so that a second server on the checkout takes another slot
    CacheLock: IFileLock;
    CacheDir: string;
    // Directories in which 'nik test' looks for test units
    TestRoots: TStringArray;
    // The unit directories of the project itself (entry directory first), without those of its packages
    UnitDirs: TStringArray;
    // The packages of the project, resolved offline from the cache and local paths
    Packages: TPackageResolutionResult;
  end;

  { What the project check compiles: the entry, or the generated test runner of a package. }
  TNikProjectCheckTarget = record
    EntryPath: string;
    // Search directories beyond those of the context (the test units and the runner of a package)
    ExtraUnitDirs: TStringArray;
  end;

  TNikFileDiagnostics = record
    NormalizedKey: string;
    Uri: string;
    Diagnostics: TLspDiagnosticArray;
  end;
  TNikFileDiagnosticsArray = array of TNikFileDiagnostics;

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

const
  { Owner key of the project check's diagnostics; no document URI can take this form. }
  LspProjectCheckOwnerKey = 'nik:project-check';

type
  { Non-blocking child ppc* -Cn semantic/syntax checker with unsaved editor buffer overlay. }
  TNikAsyncCompilerCheck = class
  private
    FRun: TFpcAsyncRun;
    FProjectDir: string;
    FOwnerKey: string;
    FOwnerUri: string;
    FOwnerFilePath: string;
    FOverlayEntries: TNikOverlayFileEntryArray;
    FLongStrings: Boolean;
    function MapOverlayPathToRealPath(const ADiagFilePath: string; out AClientUri: string): string;
    procedure AddModeWithoutLongStrings(var Buckets: TNikFileDiagnosticsArray);
  public
    { LongStrings: the project compiles with long strings (build.longStrings), so a {$mode} that turns
      them off in the owner document gets a warning. }
    constructor Create(const AOwnerKey, AOwnerUri, AOwnerFilePath, AProjectDir: string;
      const AOverlayEntries: TNikOverlayFileEntryArray; ARun: TFpcAsyncRun; LongStrings: Boolean);
    destructor Destroy; override;

    { Drains pipe output without blocking; returns True once child compiler has exited. }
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
  end;

  { What the project check last reported per file. The compiler reports a unit only when it compiles it, not
    when it takes it from its .ppu: a run replaces the entries of the files it compiled or reported, and the
    other files keep theirs as long as they are unchanged. }
  TNikProjectDiagnosticsStore = class
  private
    FEntries: TNikFileDiagnosticsArray;
    FAges: array of TDateTime;
    function IndexOf(const Key: string): Integer;
  public
    { Batches: CollectDiagnostics of a run with IncludeCompiledFiles, also of a run that was stopped (the
      units it finished have their .ppu and are not compiled again). }
    procedure Update(const Batches: TNikFileDiagnosticsArray);
    { The entries with diagnostics; drops those whose file changed or disappeared since. }
    function Current: TNikFileDiagnosticsArray;
    procedure Clear;
  end;

function ResolveLspWorkspace(const ARootDir, AManifestOverride, AProfileName: string;
  out AContext: TNikWorkspaceContext; out AWarningMsg: string): Boolean;

{ Same as ResolveLspWorkspace but resolved for the 'test' overlay (test.build + test.dependencies) used for
  *_test.pas / *.test.pas documents. }
function ResolveLspTestWorkspace(const ARootDir, AManifestOverride, AProfileName: string;
  out AContext: TNikWorkspaceContext; out AWarningMsg: string): Boolean;

{ True when AFilePath follows the test unit naming convention and is analyzed in the test context. }
function IsLspTestDocument(const AFilePath: string): Boolean;

{ What CodeTools needs of ManifestPath when no compiler is installed (ResolveLspWorkspace then fails): the
  build settings, search paths, entry, test roots and packages (offline, as far as they are at hand) of the
  manifest alone, and the installed SDK it asks for even without a compiler (for its sources), for the target
  of Context or else the host, written into Context, which keeps its other fields. Raises ENikError for an
  invalid manifest or an unknown profile. }
function ResolveLspWorkspaceWithoutCompiler(const ManifestPath, ProfileName: string; ForTest: Boolean;
  var Context: TNikWorkspaceContext): Boolean;

function ValidateManifestTextForLsp(const AManifestPath, AText, AProfileName: string;
  out ADiagnostics: TLspDiagnosticArray): Boolean;

procedure EnsureFreshLspCompilerCache(const AContext: TNikWorkspaceContext);

procedure SyncOpenDocumentsOverlay(const AContext: TNikWorkspaceContext;
  ADocStore: TLspDocumentStore; out AEntries: TNikOverlayFileEntryArray);

function StartAsyncLspCompilerCheck(const AContext: TNikWorkspaceContext;
  const AOwnerUri, AActiveFilePath: string;
  ADocStore: TLspDocumentStore): TNikAsyncCompilerCheck;

{ Compiler arguments that check TargetFile (an open document's overlay copy or a file on disk) whose
  original is CheckedOrigPath: the arguments of the build with TargetFile as entry. The checked file's
  directory comes first, as the build puts the entry's directory first; a search directory that holds open
  documents is preceded by their overlay directory, other overlay directories are not searched. }
function BuildLspCheckArgs(const AContext: TNikWorkspaceContext; const TargetFile, CheckedOrigPath: string;
  const OverlayEntries: TNikOverlayFileEntryArray): TStringArray;

{ Free Pascal options CodeTools evaluates for the workspace (dialect, defines, search paths), taken from the
  compiler arguments of the check. }
function LspCodeToolsFpcOptions(const AContext: TNikWorkspaceContext): TStringArray;

{ What the project check of Context compiles: the entry of 'nik build', or for a package the test runner of
  'nik test', generated next to the cache of the check (never into the runner directory of 'nik test') and
  without the Windows resource, which only a linked runner needs. False with Reason when there is nothing to
  compile (no entry, a package without tests, or test units 'nik test' rejects). }
function ResolveLspProjectCheckTarget(const Context: TNikWorkspaceContext;
  out Target: TNikProjectCheckTarget; out Reason: string): Boolean;

{ Compiler arguments of the project check: those of the check of Target's entry (the open buffer of the entry
  when it is open), with Target's extra search directories. }
function BuildLspProjectCheckArgs(const Context: TNikWorkspaceContext; const Target: TNikProjectCheckTarget;
  const OverlayEntries: TNikOverlayFileEntryArray): TStringArray;

{ The unit directory of the project check, next to the one of the document checks: units a document check
  compiled would not be compiled (and reported) by the project check. }
function LspProjectCheckCacheDir(const Context: TNikWorkspaceContext): string;

{ Starts the project check of Context (owner LspProjectCheckOwnerKey); nil with Reason when there is nothing
  to compile. FreshCache empties its unit directory first, so that every unit is compiled and reported once;
  units compiled before this server started have no diagnostics in its store. }
function StartAsyncLspProjectCheck(const Context: TNikWorkspaceContext; DocStore: TLspDocumentStore;
  FreshCache: Boolean; out Reason: string): TNikAsyncCompilerCheck;

{ Shown followed by the diagnostics of Added that are not in it yet (same range, severity and message). }
function MergeLspDiagnostics(const Shown, Added: TLspDiagnosticArray): TLspDiagnosticArray;

implementation

uses
  StrUtils, nik.host, nik.paths, nik.sdk, nik.sdk.resolve, nik.sdk.resolve.cross,
  nik.sdk.component.targetunits,
  nik.sdk.component.crosstools,
  nik.sdk.component.sysroot, nik.cross,
  nik.test.discovery, nik.test.runner, nik.compiler,
  nik.manifest.io, nik.manifest.resolve, nik.manifest.kind, nik.project, nik.gen,
  nik.lsp.manifest, nik.pkg.lock, nik.pkg.resolve, nik.protocol.rpc.utf16, nik.fpc.catalog,
  nik.lsp.directives;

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

function ComputeLspCacheFingerprint(const ASpec: TCompileSpec): string;
var
  Prepared: TPreparedCompile;
begin
  Prepared := Default(TPreparedCompile);
  Prepared.Spec := ASpec;
  Prepared.CompilerArgs := TFpcClient.BuildArgs(Prepared.Spec);
  Result := ComputeCompileCacheFingerprint(Prepared);
end;

procedure EnsureFreshLspCompilerCache(const AContext: TNikWorkspaceContext);
var
  UnitsDir, ExpectedFp: string;
begin
  UnitsDir := AContext.CacheSlot.UnitsDir;
  if UnitsDir = '' then
    UnitsDir := AContext.CacheDir;
  if UnitsDir = '' then
    Exit;

  ExpectedFp := AContext.ConfigFingerprint;
  if ExpectedFp = '' then
    ExpectedFp := ComputeLspCacheFingerprint(AContext.CompileSpec);

  EnsureUnitCacheFingerprint(UnitsDir, ExpectedFp, False);
  TouchCacheSlotUsed(AContext.CacheSlot);
end;

procedure SyncOpenDocumentsOverlay(const AContext: TNikWorkspaceContext;
  ADocStore: TLspDocumentStore; out AEntries: TNikOverlayFileEntryArray);
var
  OverlayRoot, ProjPrefix, OrigPath, RelSubpath, OverlayPath, EffectiveOverlayBytes: string;
  I, OutCount: Integer;
  Doc: TLspDocument;
  InsideProject, HasLeadingBom: Boolean;
begin
  AEntries := nil;
  OverlayRoot := AContext.CacheSlot.OverlayDir;
  if (OverlayRoot = '') and (AContext.CacheDir <> '') then
    OverlayRoot := JoinPath(AContext.CacheDir, 'overlay');
  if OverlayRoot = '' then
    Exit;

  OutCount := 0;

  if (ADocStore <> nil) and (ADocStore.Count > 0) then
  begin
    ProjPrefix := IncludeTrailingPathDelimiter(ExpandFileName(AContext.ProjectDir));
    SetLength(AEntries, ADocStore.Count);

    for I := 0 to ADocStore.Count - 1 do
    begin
      Doc := ADocStore[I];
      if (Doc = nil) or (Trim(Doc.FilePath) = '') or (not IsPascalSourceOrIncludeFile(Doc.FilePath)) then
        Continue;

      OrigPath := ExpandFileName(NormalizeNativeSeparators(Doc.FilePath));
      {$IFDEF WINDOWS}
      InsideProject := (Length(OrigPath) > Length(ProjPrefix)) and
                       SameText(Copy(OrigPath, 1, Length(ProjPrefix)), ProjPrefix);
      {$ELSE}
      InsideProject := (Length(OrigPath) > Length(ProjPrefix)) and
                       (Copy(OrigPath, 1, Length(ProjPrefix)) = ProjPrefix);
      {$ENDIF}

      if InsideProject then
        RelSubpath := Copy(OrigPath, Length(ProjPrefix) + 1, MaxInt)
      else
        RelSubpath := JoinPath(JoinPath('_ext', Fnv1aHex32(ExtractFileDir(OrigPath))), ExtractFileName(OrigPath));

      // Preserve original disk UTF-8 BOM on overlay files (VS Code strips BOM in didOpen/didChange,
      // which otherwise triggers FPC error 2089 when an open unit includes a BOM-prefixed .inc file on disk).
      HasLeadingBom := (Length(Doc.Text) >= 3) and
                       (Doc.Text[1] = #$EF) and (Doc.Text[2] = #$BB) and (Doc.Text[3] = #$BF);
      if (not HasLeadingBom) and DiskFileHasUtf8Bom(OrigPath) then
        EffectiveOverlayBytes := #$EF#$BB#$BF + Doc.Text
      else
        EffectiveOverlayBytes := Doc.Text;

      OverlayPath := JoinPath(OverlayRoot, RelSubpath);
      if not FileContentEquals(OverlayPath, EffectiveOverlayBytes) then
      begin
        try
          WriteOverlayFileUtf8(OverlayPath, EffectiveOverlayBytes);
        except
          Continue;
        end;
      end;

      AEntries[OutCount].RelSlashSuffix := '/overlay/' + ToForwardSlashLower(RelSubpath);
      AEntries[OutCount].OverlayPath := OverlayPath;
      AEntries[OutCount].OrigPath := OrigPath;
      AEntries[OutCount].ClientUri := Doc.Uri;
      AEntries[OutCount].Text := Doc.Text;
      Inc(OutCount);
    end;
    SetLength(AEntries, OutCount);
  end;

  if DirectoryExists(OverlayRoot) then
    PruneOverlayDirRecursive(OverlayRoot, AEntries);
end;

{ The nik.yaml the client names with --manifest, otherwise the one in the workspace folder; '' when the
  workspace folder has none. Neither the parents of the folder nor the working directory of the server count:
  the client decides which folder is the project. }
function FindManifestNear(const ARootDir, AManifestOverride: string): string;
begin
  if Trim(AManifestOverride) <> '' then
    Exit(FindManifestFile(AManifestOverride));
  Result := '';
  if (ARootDir <> '') and DirectoryExists(ARootDir) then
    Result := ManifestInDir(ARootDir);
end;

{ Line (0-based) and message for a diagnostic of the manifest error E in ManifestPath: an ESourceError of
  that file gives its line and detail, any other error stands at the first line with its whole message. }
procedure ManifestErrorLocation(const ManifestPath: string; E: Exception; out Line0: Integer;
  out Msg: string);
var
  Located: ESourceError;
begin
  Line0 := 0;
  Msg := Trim(E.Message);
  if (ManifestPath = '') or (not (E is ESourceError)) then
    Exit;
  Located := ESourceError(E);
  if not SameFileName(Located.Path, ManifestPath) then
    Exit;
  if Located.Line > 0 then
    Line0 := Located.Line - 1;
  Msg := Trim(Located.Detail);
end;

function ValidateManifestTextForLsp(const AManifestPath, AText, AProfileName: string;
  out ADiagnostics: TLspDiagnosticArray): Boolean;
var
  ProjDir, EffProfile, CleanMsg: string;
  Parsed: TParsedManifest;
  TempDoc: TLspDocument;
  Line0: Integer;
begin
  ADiagnostics := nil;
  ProjDir := ExcludeTrailingPathDelimiter(ExtractFileDir(ExpandFileName(AManifestPath)));
  EffProfile := Trim(AProfileName);
  if EffProfile = '' then
    EffProfile := DefaultProfileName;

  try
    Parsed := ParseManifestText(AText, AManifestPath, ProjDir);
    ResolveManifestConfig(Parsed, EffProfile, GetHostPlatform,
      ResolvesForTests(Parsed, False),
      ArtifactKindOf(Parsed.Kind).ProducesBinary);
    if AManifestPath <> '' then
    begin
      TempDoc := TLspDocument.Create(FilePathToUri(AManifestPath), 'yaml', 0, AText);
      try
        ADiagnostics := BuildManifestPathDiagnostics(AManifestPath, TempDoc, Parsed, EffProfile);
      finally
        TempDoc.Free;
      end;
    end;
    Result := True;
  except
    on E: Exception do
    begin
      ManifestErrorLocation(AManifestPath, E, Line0, CleanMsg);
      SetLength(ADiagnostics, 1);
      ADiagnostics[0] := Default(TLspDiagnostic);
      ADiagnostics[0].Range := TLspRange.SingleLine(Line0, 0, 200);
      ADiagnostics[0].Severity := ldsError;
      ADiagnostics[0].Source := 'nik.yaml';
      ADiagnostics[0].Message := CleanMsg;
      Result := False;
    end;
  end;
end;

function ResolveLspWorkspaceCore(const ARootDir, AManifestOverride, AProfileName: string;
  AForTest: Boolean; out AContext: TNikWorkspaceContext; out AWarningMsg: string): Boolean;
var
  ManifestFile, EffProfile, CleanErr, FallbackHostVer, EntryFile, EffectiveCfg, CrossProblem: string;
  Parsed: TParsedManifest;
  Manifest: TResolvedManifest;
  ForTestFlag, LoadedFromManifest, DummyAutoInstalled, UseCrossCompile: Boolean;
  ErrLine0: Integer;
  TargetOpts: TProjectTargetOptions;
  PkgOpts: TPackageResolveOptions;
  PkgRes: TPackageResolutionResult;
  Slot: TCacheSlot;
  Generated: TGeneratedFiles;
  ExtraUnitPaths: TStringArray;
  Cross: TCrossSetup;
begin
  AContext := Default(TNikWorkspaceContext);
  AWarningMsg := '';
  EffProfile := Trim(AProfileName);
  if EffProfile = '' then
    EffProfile := DefaultProfileName;
  AContext.ProfileName := EffProfile;

  ManifestFile := '';
  try
    ManifestFile := FindManifestNear(ARootDir, AManifestOverride);
  except
    on E: Exception do
      AWarningMsg := E.Message;
  end;

  LoadedFromManifest := False;
  if ManifestFile <> '' then
  begin
    AContext.ManifestPath := ExpandFileName(NormalizeNativeSeparators(ManifestFile));
    AContext.ProjectDir := ExcludeTrailingPathDelimiter(ExtractFileDir(AContext.ManifestPath));
    try
      Parsed := LoadManifestFile(AContext.ManifestPath);
      AContext.HasManifest := True;
      AContext.ManifestKind := Parsed.Kind;

      ForTestFlag := ResolvesForTests(Parsed, AForTest);

      // The manifest and SDK resolution of 'nik build' / 'nik test', but never installing an SDK
      TargetOpts := Default(TProjectTargetOptions);
      TargetOpts.ProfileName := EffProfile;
      if ForTestFlag then
        TargetOpts.Role := ptrTestRunner
      else
        TargetOpts.Role := ptrMainArtifact;
      TargetOpts.Offline := True;
      TargetOpts.AutoInstallSdk := False;
      TargetOpts.QuietSdkInstall := True;
      if TryDetectInstalledHostVersion(FallbackHostVer) then
        TargetOpts.UnpinnedFpcVersion := FallbackHostVer;
      Manifest := ResolveProjectTargetManifest(Parsed, TargetOpts, AContext.HostSdk, DummyAutoInstalled,
        AContext.Target, AContext.IsCrossBuild);
      AContext.TestRoots := TestDiscoveryRoots(AContext.ProjectDir, Manifest.Entry, Manifest.UnitPaths);
      AContext.UnitDirs := Manifest.AbsUnitDirs;

      if AForTest then
        Slot := csLspTest
      else
        Slot := csLspBuild;
      AContext.CacheSlot := ResolveCacheSlotPathsForTarget(AContext.ProjectDir, AContext.HostSdk.Manifest.Id,
        AContext.ProfileName, AContext.Target, AContext.IsCrossBuild, Slot);
      // Before any path of the slot is used: another server on this checkout may hold it
      AContext.CacheLock := AcquireFreeSlot(AContext.CacheSlot);
      AContext.CacheDir := AContext.CacheSlot.SlotDir;

      // The generated unit 'nikmanifest' (never the Windows resource) keeps 'uses nikmanifest' resolvable
      ExtraUnitPaths := nil;
      try
        Generated := GenerateNikManifestUnit(Manifest, AContext.HostSdk, AContext.Target,
          AContext.CacheSlot.GenDir);
        if Generated.UnitChanged then
          DiscardCompiledNikManifest(AContext.CacheSlot.UnitsDir);
        if Generated.Generated then
          AppendArg(ExtraUnitPaths, Generated.Dir);
      except
        on E: Exception do
          if AWarningMsg = '' then
            AWarningMsg := E.Message;
      end;

      // Resolve direct & transitive local/cached packages non-blockingly (never stall LSP on network I/O)
      PkgOpts := Default(TPackageResolveOptions);
      PkgOpts.Offline := True;
      PkgOpts.AllowLockWrite := False;
      PkgOpts.SoftMissingForLsp := True;
      try
        PkgRes := ResolveProjectPackages(
          Parsed, Manifest,
          AContext.Target,
          PkgOpts
        );
        if Length(PkgRes.MissingPackages) > 0 then
          AWarningMsg := Format(
            'Uncached dependencies (%s) — run ''nik pkg fetch'' or ''nik build'' to populate ~/.nikrun/cache/pkg.',
            [PkgRes.MissingPackages[0]]);
      except
        on E: Exception do
        begin
          PkgRes := Default(TPackageResolutionResult);
          AWarningMsg := E.Message;
        end;
      end;
      AContext.Packages := PkgRes;

      // A missing entry file fails 'nik build'; the open files can still be checked
      if Trim(Manifest.Entry) <> '' then
      begin
        EntryFile := ResolveRelativePath(AContext.ProjectDir, Manifest.Entry);
        if not FileExists(EntryFile) then
        begin
          if AWarningMsg = '' then
            AWarningMsg := Format('%s: Entry source file not found: %s', [AContext.ManifestPath, EntryFile]);
          Manifest.Entry := '';
        end;
      end;

      UseCrossCompile := AContext.IsCrossBuild and
        TryFindInstalledCrossSetup(AContext.HostSdk, AContext.Target, Cross, CrossProblem);
      if AContext.IsCrossBuild and (not UseCrossCompile) and (AWarningMsg = '') then
        AWarningMsg := CrossProblem;
      if UseCrossCompile then
      begin
        EffectiveCfg := GenerateCrossFpcCfg(AContext.HostSdk, Cross.TargetUnits, AContext.Target,
          CrossFpcCfgPath(AContext.CacheSlot.GenDir, AContext.Target), Cross.Toolchain);
        AContext.CompileSpec := BuildCompileSpecFromManifest(Manifest, AContext.HostSdk,
          EffectiveCfg, PkgRes, cakCheckOnly, False, ExtraUnitPaths,
          AContext.Target, True);
        if Cross.Toolchain.HasCrossTools then
          AContext.CompileSpec.CrossToolsId := Cross.Toolchain.CrossTools.Manifest.Id;
        AContext.CompileSpec.SysrootPath := Cross.EffectiveSysrootPath;
      end
      else
        AContext.CompileSpec := BuildCompileSpecFromManifest(Manifest, AContext.HostSdk,
          ResolveSdkFpcCfgPath(AContext.HostSdk), PkgRes, cakCheckOnly, False, ExtraUnitPaths);
      AContext.CompileSpec.UnitOutputDir := AContext.CacheSlot.UnitsDir;
      AContext.ConfigFingerprint := ComputeLspCacheFingerprint(AContext.CompileSpec);

      LoadedFromManifest := True;
    except
      on E: Exception do
      begin
        ManifestErrorLocation(AContext.ManifestPath, E, ErrLine0, CleanErr);
        AContext.HasManifestError := True;
        AContext.ManifestErrorLine := ErrLine0;
        AContext.ManifestErrorMessage := CleanErr;
        AWarningMsg := E.Message;
      end;
    end;
  end;

  if not LoadedFromManifest then
  begin
    if AWarningMsg = '' then
      AWarningMsg := 'No nik.yaml found in workspace (run ''nik init'' to configure toolchain and build settings).';
    Exit(False);
  end;

  Result := FileExists(AContext.CompileSpec.CompilerBinary);
end;

function ResolveLspWorkspace(const ARootDir, AManifestOverride, AProfileName: string;
  out AContext: TNikWorkspaceContext; out AWarningMsg: string): Boolean;
begin
  Result := ResolveLspWorkspaceCore(ARootDir, AManifestOverride, AProfileName, False, AContext, AWarningMsg);
end;

function ResolveLspTestWorkspace(const ARootDir, AManifestOverride, AProfileName: string;
  out AContext: TNikWorkspaceContext; out AWarningMsg: string): Boolean;
begin
  Result := ResolveLspWorkspaceCore(ARootDir, AManifestOverride, AProfileName, True, AContext, AWarningMsg);
end;

{ The installed SDK the manifest asks for, found offline and without installing; it may lack a compiler, while
  its sources can still be read. }
function TryFindInstalledSdkOffline(const ProjectDir: string;
  const Resolved: TResolvedManifest; out Sdk: TInstalledCompiler): Boolean;
var
  Pins: TSdkPinArray;
  EffFpcSpec: string;
  DummyAutoInstalled: Boolean;
begin
  Sdk := Default(TInstalledCompiler);
  Result := False;
  try
    Pins := LoadLockFile(ProjectDir).Toolchain;
  except
    on ENikError do
      Pins := nil;
  end;

  EffFpcSpec := Trim(Resolved.FpcSpec);
  if EffFpcSpec = '' then
    if not TryDetectInstalledHostVersion(EffFpcSpec) then
      Exit(False);

  try
    Sdk := ResolveProjectSdk(
      EffFpcSpec, Resolved.TargetSpec,
      False, True, True, False,
      Pins, DummyAutoInstalled
    );
    Result := Sdk.InstallPath <> '';
  except
    on ENikError do
      Result := False;
  end;
end;

function ResolveLspWorkspaceWithoutCompiler(const ManifestPath, ProfileName: string; ForTest: Boolean;
  var Context: TNikWorkspaceContext): Boolean;
var
  Parsed: TParsedManifest;
  Resolved: TResolvedManifest;
  Target: TPlatform;
  PkgOpts: TPackageResolveOptions;
  I: Integer;
begin
  Target := Context.Target;
  if (Target.Os = osUnknown) or (Target.CpuArch = caUnknown) then
    Target := GetHostPlatform;
  Parsed := LoadManifestFile(ManifestPath);
  Resolved := ResolveManifestConfig(Parsed, ProfileName, Target, ResolvesForTests(Parsed, ForTest), False);
  if (Context.HostSdk.InstallPath = '') and
     TryFindInstalledSdkOffline(Parsed.ProjectDir, Resolved, Context.HostSdk) and
     (Context.Target.Os = osUnknown) and (Context.HostSdk.Manifest.HostOs <> '') then
  begin
    // Without a target of its own the project builds for the host of the SDK
    Target := Context.HostSdk.Manifest.HostPlatform;
    Resolved := ResolveManifestConfig(Parsed, ProfileName, Target, ResolvesForTests(Parsed, ForTest), False);
  end;

  PkgOpts := Default(TPackageResolveOptions);
  PkgOpts.Offline := True;
  PkgOpts.AllowLockWrite := False;
  PkgOpts.SoftMissingForLsp := True;
  try
    Context.Packages := ResolveProjectPackages(Parsed, Resolved, Target, PkgOpts);
  except
    // Without its packages the project itself can still be read
    Context.Packages := Default(TPackageResolutionResult);
  end;

  Context.HasManifest := True;
  Context.HasManifestError := False;
  Context.ManifestErrorLine := 0;
  Context.ManifestErrorMessage := '';
  Context.ManifestKind := Parsed.Kind;
  Context.ProjectDir := Parsed.ProjectDir;
  Context.ManifestPath := Parsed.ManifestPath;
  Context.ProfileName := ProfileName;
  Context.TestRoots := TestDiscoveryRoots(Parsed.ProjectDir, Resolved.Entry, Resolved.UnitPaths);
  Context.UnitDirs := Resolved.AbsUnitDirs;

  // Mode, mode switches and defines reach CodeTools through the options of LspCodeToolsFpcOptions
  Context.CompileSpec.Build := Resolved.Build;
  Context.CompileSpec.UnitPaths := Copy(Resolved.AbsUnitDirs);
  for I := 0 to High(Context.Packages.UnitPaths) do
    AppendUniqueDir(Context.CompileSpec.UnitPaths, Context.Packages.UnitPaths[I]);
  Context.CompileSpec.IncludePaths := Copy(Resolved.AbsIncludeDirs);
  for I := 0 to High(Context.Packages.IncludePaths) do
    AppendUniqueDir(Context.CompileSpec.IncludePaths, Context.Packages.IncludePaths[I]);
  Context.CompileSpec.EntryPath := Resolved.AbsEntryPath;
  Result := True;
end;

function IsLspTestDocument(const AFilePath: string): Boolean;
begin
  Result := IsTestUnitFileName(AFilePath);
end;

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

{ TNikAsyncCompilerCheck }

constructor TNikAsyncCompilerCheck.Create(const AOwnerKey, AOwnerUri, AOwnerFilePath, AProjectDir: string;
  const AOverlayEntries: TNikOverlayFileEntryArray; ARun: TFpcAsyncRun; LongStrings: Boolean);
begin
  inherited Create;
  FOwnerKey := AOwnerKey;
  FOwnerUri := AOwnerUri;
  FOwnerFilePath := AOwnerFilePath;
  FProjectDir := AProjectDir;
  FOverlayEntries := AOverlayEntries;
  FRun := ARun;
  FLongStrings := LongStrings;
end;

procedure TNikAsyncCompilerCheck.AddModeWithoutLongStrings(var Buckets: TNikFileDiagnosticsArray);
var
  I, K, StartByte, EndByte: Integer;
  Doc: TLspDocument;
  D: TLspDiagnostic;
begin
  if (not FLongStrings) or (FOwnerUri = '') then
    Exit;
  for I := 0 to High(FOverlayEntries) do
    if FOverlayEntries[I].ClientUri = FOwnerUri then
    begin
      // The text the compiler read, as the positions of its own diagnostics
      Doc := TLspDocument.Create(FOwnerUri, 'objectpascal', 0, StripUtf8Bom(FOverlayEntries[I].Text));
      try
        if not TryFindModeWithoutLongStrings(Doc.Text, StartByte, EndByte) then
          Exit;
        D := Default(TLspDiagnostic);
        D.Range := TLspRange.Create(Doc.ByteIndexToPosition(StartByte), Doc.ByteIndexToPosition(EndByte));
      finally
        Doc.Free;
      end;
      D.Severity := ldsWarning;
      D.Source := 'nik';
      D.Message := 'This {$mode} turns long strings off: string is a ShortString (255 characters) in this ' +
        'file, although nik.yaml sets build.longStrings. Add {$H+} after it.';
      for K := 0 to High(Buckets) do
        if Buckets[K].NormalizedKey = FOwnerKey then
        begin
          SetLength(Buckets[K].Diagnostics, Length(Buckets[K].Diagnostics) + 1);
          Buckets[K].Diagnostics[High(Buckets[K].Diagnostics)] := D;
          Exit;
        end;
      SetLength(Buckets, Length(Buckets) + 1);
      Buckets[High(Buckets)].NormalizedKey := FOwnerKey;
      Buckets[High(Buckets)].Uri := FOwnerUri;
      Buckets[High(Buckets)].Diagnostics := nil;
      SetLength(Buckets[High(Buckets)].Diagnostics, 1);
      Buckets[High(Buckets)].Diagnostics[0] := D;
      Exit;
    end;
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
  Result := FRun.PollFinished;
end;

procedure TNikAsyncCompilerCheck.Abort;
begin
  if FRun <> nil then
    FRun.Abort;
end;

function TNikAsyncCompilerCheck.MapOverlayPathToRealPath(const ADiagFilePath: string;
  out AClientUri: string): string;
var
  SlashLower, Suffix, BaseName: string;
  I, MatchIdx, MatchCount: Integer;
begin
  AClientUri := '';
  Result := ADiagFilePath;
  if ADiagFilePath = '' then
    Exit;

  SlashLower := ToForwardSlashLower(ADiagFilePath);
  for I := 0 to High(FOverlayEntries) do
  begin
    if SameFilePathNative(ADiagFilePath, FOverlayEntries[I].OverlayPath) then
    begin
      AClientUri := FOverlayEntries[I].ClientUri;
      Exit(FOverlayEntries[I].OrigPath);
    end;

    Suffix := FOverlayEntries[I].RelSlashSuffix;
    if (Suffix <> '') and (Length(SlashLower) >= Length(Suffix)) and
       (Copy(SlashLower, Length(SlashLower) - Length(Suffix) + 1, Length(Suffix)) = Suffix) then
    begin
      AClientUri := FOverlayEntries[I].ClientUri;
      Exit(FOverlayEntries[I].OrigPath);
    end;
  end;

  // Fallback when FPC omits directory paths on module-level fatal lines (e.g. bare 'OrderDomain.pas')
  if not FileExists(Result) then
  begin
    BaseName := ExtractFileName(ADiagFilePath);
    if BaseName <> '' then
    begin
      if (FOwnerFilePath <> '') and SameText(BaseName, ExtractFileName(FOwnerFilePath)) then
      begin
        AClientUri := FOwnerUri;
        Exit(FOwnerFilePath);
      end;
      MatchIdx := -1;
      MatchCount := 0;
      for I := 0 to High(FOverlayEntries) do
        if SameText(BaseName, ExtractFileName(FOverlayEntries[I].OrigPath)) then
        begin
          MatchIdx := I;
          Inc(MatchCount);
        end;
      if MatchCount = 1 then
      begin
        AClientUri := FOverlayEntries[MatchIdx].ClientUri;
        Exit(FOverlayEntries[MatchIdx].OrigPath);
      end;
    end;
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
  I, BucketIdx, Line0, Col1Byte, EndByte1, Col0, EndCol0: Integer;
  D: TCompilerDiagnostic;
  LspD: TLspDiagnostic;
  OpenDoc: TLspDocument;

  function FindOrAddBucket(const ANormKey, AUri: string): Integer;
  var
    K: Integer;
  begin
    for K := 0 to High(Buckets) do
      if Buckets[K].NormalizedKey = ANormKey then
        Exit(K);
    Result := Length(Buckets);
    SetLength(Buckets, Result + 1);
    Buckets[Result].NormalizedKey := ANormKey;
    Buckets[Result].Uri := AUri;
    Buckets[Result].Diagnostics := nil;
  end;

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
    Idx, K: Integer;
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
          for K := 0 to High(FOverlayEntries) do
            if FOverlayEntries[K].ClientUri = OverlayClientUri then
            begin
              Lines.Text := StripUtf8Bom(FOverlayEntries[K].Text);
              Break;
            end;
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

      BucketIdx := FindOrAddBucket(DiagKey, DiagUri);
      SetLength(Buckets[BucketIdx].Diagnostics, Length(Buckets[BucketIdx].Diagnostics) + 1);
      Buckets[BucketIdx].Diagnostics[High(Buckets[BucketIdx].Diagnostics)] := LspD;
    end;
  finally
    DiskFiles.Free;
  end;

  if IncludeCompiledFiles then
    for I := 0 to High(Parsed.CompiledFiles) do
    begin
      ResolveFile(Parsed.CompiledFiles[I], DiagUri, DiagKey, RealPath, OverlayUri, OpenDoc);
      FindOrAddBucket(DiagKey, DiagUri);
    end;

  AddModeWithoutLongStrings(Buckets);
  Result := Buckets;
end;

{ The overlay copy of OrigPath when it is open in the editor, else OrigPath when it exists, else ''. }
function OverlayCopyOrFile(const OrigPath: string; const OverlayEntries: TNikOverlayFileEntryArray): string;
var
  I: Integer;
begin
  for I := 0 to High(OverlayEntries) do
    if SameFilePathNative(OrigPath, OverlayEntries[I].OrigPath) then
      Exit(OverlayEntries[I].OverlayPath);
  if FileExists(OrigPath) then
    Result := OrigPath
  else
    Result := '';
end;

function StartAsyncLspCompilerCheck(const AContext: TNikWorkspaceContext;
  const AOwnerUri, AActiveFilePath: string;
  ADocStore: TLspDocumentStore): TNikAsyncCompilerCheck;
var
  OverlayEntries: TNikOverlayFileEntryArray;
  Args: TStringArray;
  TargetFile, CheckedOrigPath, ActiveOrigPath, EffectiveOwnerUri, OwnerKey: string;
  Fpc: TFpcClient;
  Run: TFpcAsyncRun;
begin
  Result := nil;
  if (AContext.CompileSpec.CompilerBinary = '') or (not FileExists(AContext.CompileSpec.CompilerBinary)) then
    Exit;

  EnsureDirExists(AContext.CacheDir);
  EnsureFreshLspCompilerCache(AContext);
  TouchCacheSlotUsed(AContext.CacheSlot);
  SyncOpenDocumentsOverlay(AContext, ADocStore, OverlayEntries);

  TargetFile := '';
  CheckedOrigPath := '';
  ActiveOrigPath := '';
  if Trim(AActiveFilePath) <> '' then
    ActiveOrigPath := ExpandFileName(NormalizeNativeSeparators(AActiveFilePath));

  // 1. Prefer checking the active compilable Pascal unit/program (using its live overlay buffer if open)
  if (ActiveOrigPath <> '') and IsPascalSourceFile(ActiveOrigPath) then
  begin
    TargetFile := OverlayCopyOrFile(ActiveOrigPath, OverlayEntries);
    if TargetFile <> '' then
      CheckedOrigPath := ActiveOrigPath;
  end;

  // 2. Fallback to the entry (e.g. when editing an .inc include file)
  if (TargetFile = '') and (AContext.CompileSpec.EntryPath <> '') then
  begin
    TargetFile := OverlayCopyOrFile(AContext.CompileSpec.EntryPath, OverlayEntries);
    if TargetFile <> '' then
      CheckedOrigPath := AContext.CompileSpec.EntryPath;
  end;

  if TargetFile = '' then
    Exit;

  Args := BuildLspCheckArgs(AContext, TargetFile, CheckedOrigPath, OverlayEntries);

  EffectiveOwnerUri := AOwnerUri;
  if (EffectiveOwnerUri = '') and (ActiveOrigPath <> '') then
    EffectiveOwnerUri := FilePathToUri(ActiveOrigPath);
  if EffectiveOwnerUri = '' then
    EffectiveOwnerUri := FilePathToUri(TargetFile);
  OwnerKey := DocumentUriKey(EffectiveOwnerUri);

  Fpc := TFpcClient.Create(AContext.CompileSpec.CompilerBinary, AContext.CompileSpec.CompilerBinDir);
  try
    Run := Fpc.StartCheck(AContext.ProjectDir, Args);
  finally
    Fpc.Free;
  end;
  Result := TNikAsyncCompilerCheck.Create(
    OwnerKey, EffectiveOwnerUri, ActiveOrigPath, AContext.ProjectDir, OverlayEntries, Run,
    AContext.CompileSpec.Build.LongStrings
  );
end;

{ Dirs in order, each preceded by the overlay directories of the open documents that come from it. }
function WithOverlayDirs(const Dirs: TStringArray; const OverlayEntries: TNikOverlayFileEntryArray): TStringArray;
var
  I, J: Integer;
begin
  Result := nil;
  for I := 0 to High(Dirs) do
  begin
    for J := 0 to High(OverlayEntries) do
      if SameFilePathNative(ExtractFileDir(OverlayEntries[J].OrigPath), Dirs[I]) then
        AppendUniqueDir(Result, ExtractFileDir(OverlayEntries[J].OverlayPath));
    AppendUniqueDir(Result, Dirs[I]);
  end;
end;

function BuildLspCheckArgs(const AContext: TNikWorkspaceContext; const TargetFile, CheckedOrigPath: string;
  const OverlayEntries: TNikOverlayFileEntryArray): TStringArray;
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
  Spec.UnitPaths := WithOverlayDirs(UnitDirs, OverlayEntries);
  Spec.IncludePaths := WithOverlayDirs(IncludeDirs, OverlayEntries);

  Result := TFpcClient.BuildArgs(Spec);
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

function LspProjectCheckCacheDir(const Context: TNikWorkspaceContext): string;
begin
  Result := Context.CacheSlot.ProjectCheckDir;
  if Result = '' then
    Result := JoinPath(Context.CacheDir, 'project');
end;

function BuildLspProjectCheckArgs(const Context: TNikWorkspaceContext; const Target: TNikProjectCheckTarget;
  const OverlayEntries: TNikOverlayFileEntryArray): TStringArray;
var
  Extended: TNikWorkspaceContext;
  TargetFile: string;
  I: Integer;
begin
  Extended := Context;
  Extended.CompileSpec.UnitOutputDir := LspProjectCheckCacheDir(Context);
  Extended.CompileSpec.UnitPaths := Copy(Context.CompileSpec.UnitPaths);
  for I := 0 to High(Target.ExtraUnitDirs) do
    AppendUniqueDir(Extended.CompileSpec.UnitPaths, Target.ExtraUnitDirs[I]);
  TargetFile := OverlayCopyOrFile(Target.EntryPath, OverlayEntries);
  if TargetFile = '' then
    TargetFile := Target.EntryPath;
  Result := BuildLspCheckArgs(Extended, TargetFile, Target.EntryPath, OverlayEntries);
end;

function StartAsyncLspProjectCheck(const Context: TNikWorkspaceContext; DocStore: TLspDocumentStore;
  FreshCache: Boolean; out Reason: string): TNikAsyncCompilerCheck;
var
  Target: TNikProjectCheckTarget;
  OverlayEntries: TNikOverlayFileEntryArray;
  Args: TStringArray;
  Fpc: TFpcClient;
  Run: TFpcAsyncRun;
begin
  Result := nil;
  Reason := '';
  if (Context.CompileSpec.CompilerBinary = '') or (not FileExists(Context.CompileSpec.CompilerBinary)) then
  begin
    Reason := 'the compiler of the SDK was not found';
    Exit;
  end;
  if not ResolveLspProjectCheckTarget(Context, Target, Reason) then
    Exit;

  // The overlay of the checks of the open documents, but units of its own
  EnsureDirExists(Context.CacheDir);
  EnsureFreshLspCompilerCache(Context);
  TouchCacheSlotUsed(Context.CacheSlot);
  if FreshCache then
    DeleteDirectoryRecursive(LspProjectCheckCacheDir(Context));
  EnsureDirExists(LspProjectCheckCacheDir(Context));
  SyncOpenDocumentsOverlay(Context, DocStore, OverlayEntries);
  Args := BuildLspProjectCheckArgs(Context, Target, OverlayEntries);
  Fpc := TFpcClient.Create(Context.CompileSpec.CompilerBinary, Context.CompileSpec.CompilerBinDir);
  try
    Run := Fpc.StartCheck(Context.ProjectDir, Args);
  finally
    Fpc.Free;
  end;
  Result := TNikAsyncCompilerCheck.Create(LspProjectCheckOwnerKey, '', Target.EntryPath, Context.ProjectDir,
    OverlayEntries, Run, False);
end;

{ TNikProjectDiagnosticsStore }

function FileChangeTime(const Uri: string; out Age: TDateTime): Boolean;
begin
  Age := 0;
  Result := FileAge(UriToFilePath(Uri), Age);
end;

function TNikProjectDiagnosticsStore.IndexOf(const Key: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FEntries) do
    if FEntries[I].NormalizedKey = Key then
      Exit(I);
  Result := -1;
end;

procedure TNikProjectDiagnosticsStore.Update(const Batches: TNikFileDiagnosticsArray);
var
  I, Idx: Integer;
  Age: TDateTime;
begin
  for I := 0 to High(Batches) do
  begin
    Idx := IndexOf(Batches[I].NormalizedKey);
    if Idx < 0 then
    begin
      Idx := Length(FEntries);
      SetLength(FEntries, Idx + 1);
      SetLength(FAges, Idx + 1);
    end;
    FEntries[Idx] := Batches[I];
    // A file that cannot be read is dropped by the next Current
    if not FileChangeTime(Batches[I].Uri, Age) then
      Age := -1;
    FAges[Idx] := Age;
  end;
end;

function TNikProjectDiagnosticsStore.Current: TNikFileDiagnosticsArray;
var
  I, Kept: Integer;
  Age: TDateTime;
begin
  Kept := 0;
  for I := 0 to High(FEntries) do
    if FileChangeTime(FEntries[I].Uri, Age) and (Age = FAges[I]) then
    begin
      FEntries[Kept] := FEntries[I];
      FAges[Kept] := FAges[I];
      Inc(Kept);
    end;
  SetLength(FEntries, Kept);
  SetLength(FAges, Kept);

  Result := nil;
  for I := 0 to High(FEntries) do
    if Length(FEntries[I].Diagnostics) > 0 then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := FEntries[I];
    end;
end;

procedure TNikProjectDiagnosticsStore.Clear;
begin
  FEntries := nil;
  FAges := nil;
end;

function SameLspDiagnostic(const A, B: TLspDiagnostic): Boolean;
begin
  Result := (A.Range.StartPos.Line = B.Range.StartPos.Line) and
            (A.Range.StartPos.Character = B.Range.StartPos.Character) and
            (A.Range.EndPos.Line = B.Range.EndPos.Line) and
            (A.Range.EndPos.Character = B.Range.EndPos.Character) and
            (A.Severity = B.Severity) and (A.Message = B.Message) and (A.Tags = B.Tags);
end;

function MergeLspDiagnostics(const Shown, Added: TLspDiagnosticArray): TLspDiagnosticArray;
var
  I, J: Integer;
  Known: Boolean;
begin
  Result := Copy(Shown);
  for I := 0 to High(Added) do
  begin
    Known := False;
    for J := 0 to High(Result) do
      if SameLspDiagnostic(Result[J], Added[I]) then
      begin
        Known := True;
        Break;
      end;
    if not Known then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Added[I];
    end;
  end;
end;

function LspCodeToolsFpcOptions(const AContext: TNikWorkspaceContext): TStringArray;
var
  Spec: TCompileSpec;
  Args: TStringArray;
  I: Integer;
begin
  Result := nil;
  Spec := AContext.CompileSpec;
  Spec.EntryPath := '';
  Args := TFpcClient.BuildArgs(Spec);
  // Dialect, defines and search paths; CodeTools reads fpc.cfg itself and compiles nothing
  for I := 0 to High(Args) do
    if FpcArgIsCodeToolsRelevant(Args[I]) then
      AppendArg(Result, Args[I]);
end;

end.
