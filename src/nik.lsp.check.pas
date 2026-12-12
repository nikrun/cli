unit nik.lsp.check;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Process,
  nik.types, nik.fs, nik.sdk.manifest, nik.cache, nik.manifest.types, nik.compiler.types, nik.compiler.diag,
  nikrun.lsp.types, nikrun.lsp.uri, nikrun.lsp.documents;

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
    HostSdk: TInstalledSdk;
    TargetCpu: string;
    TargetOs: string;
    TargetTriplet: string;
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
    FProc: TProcess;
    FOutStream: TMemoryStream;
    FProjectDir: string;
    FOwnerKey: string;
    FOwnerUri: string;
    FOwnerFilePath: string;
    FOverlayEntries: TNikOverlayFileEntryArray;
    procedure DrainAvailableOutput;
    function MapOverlayPathToRealPath(const ADiagFilePath: string; out AClientUri: string): string;
  public
    constructor Create(const AOwnerKey, AOwnerUri, AOwnerFilePath, AProjectDir: string;
      const AOverlayEntries: TNikOverlayFileEntryArray; AProc: TProcess);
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
  *_test.pas / *.test.pas documents (see internal-notes/specs/nik-test.md, section 6). }
function ResolveLspTestWorkspace(const ARootDir, AManifestOverride, AProfileName: string;
  out AContext: TNikWorkspaceContext; out AWarningMsg: string): Boolean;

{ True when AFilePath follows the test unit naming convention and is analyzed in the test context. }
function IsLspTestDocument(const AFilePath: string): Boolean;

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
  StrUtils, nik.platform, nik.paths, nik.process, nik.sdk.manager,
  nik.target.manifest, nik.target.manager,
  nik.crosstools.manifest, nik.crosstools.manager,
  nik.sysroot.manifest, nik.sysroot.manager, nik.cross,
  nik.test.discovery, nik.test.runner, nik.compiler,
  nik.manifest.io, nik.manifest.resolve, nik.manifest.kind, nik.project, nik.gen,
  nik.pkg.types, nik.pkg.resolve, nikrun.lsp.utf16, nik.fpc.catalog;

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

function IsPascalOrIncludeExt(const AFilePath: string): Boolean;
var
  Ext: string;
begin
  Ext := LowerCase(ExtractFileExt(AFilePath));
  Result := (Ext = '.pas') or (Ext = '.pp') or (Ext = '.dpr') or (Ext = '.lpr') or (Ext = '.inc');
end;

function IsCompilableMainOrUnitExt(const AFilePath: string): Boolean;
var
  Ext: string;
begin
  Ext := LowerCase(ExtractFileExt(AFilePath));
  Result := (Ext = '.pas') or (Ext = '.pp') or (Ext = '.dpr') or (Ext = '.lpr');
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
  AssembleCompilerArgs(Prepared.Spec, Prepared.CompilerArgs);
  Result := ComputeCompileCacheFingerprint(Prepared);
end;

procedure EnsureFreshLspCompilerCache(const AContext: TNikWorkspaceContext);
var
  UnitsDir, ExpectedFp, FingerprintPath, ExistingFp: string;
begin
  UnitsDir := AContext.CacheSlot.UnitsDir;
  if UnitsDir = '' then
    UnitsDir := AContext.CacheDir;
  if UnitsDir = '' then
    Exit;

  ExpectedFp := AContext.ConfigFingerprint;
  if ExpectedFp = '' then
    ExpectedFp := ComputeLspCacheFingerprint(AContext.CompileSpec);

  EnsureDirExists(UnitsDir);
  FingerprintPath := JoinPath(UnitsDir, '.nik-cache-fingerprint');
  ExistingFp := '';
  if FileExists(FingerprintPath) then
  begin
    try
      ExistingFp := Trim(ReadFileTextUtf8(FingerprintPath));
    except
      ExistingFp := '';
    end;
  end;

  if ExistingFp = ExpectedFp then
  begin
    TouchCacheSlotUsed(AContext.CacheSlot);
    Exit;
  end;

  if DirectoryExists(UnitsDir) then
    DeleteDirectoryRecursive(UnitsDir);
  EnsureDirExists(UnitsDir);
  try
    WriteFileTextUtf8(FingerprintPath, ExpectedFp + LineEnding);
  except
    // Non-fatal if fingerprint metadata cannot be written
  end;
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
      if (Doc = nil) or (Trim(Doc.FilePath) = '') or (not IsPascalOrIncludeExt(Doc.FilePath)) then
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

function ParseManifestExceptionLocation(const AManifestPath, ARawMsg: string;
  out ALine0: Integer; out ACleanMsg: string): Boolean;
var
  Prefix, Rest, NumStr: string;
  ColonPos, ParsedLine, ErrCode: Integer;
begin
  ALine0 := 0;
  ACleanMsg := Trim(ARawMsg);
  Result := False;
  if AManifestPath = '' then
    Exit;

  Prefix := AManifestPath + ':';
  if (Length(ACleanMsg) > Length(Prefix)) and
     SameText(Copy(ACleanMsg, 1, Length(Prefix)), Prefix) then
  begin
    Rest := Copy(ACleanMsg, Length(Prefix) + 1, MaxInt);
    ColonPos := Pos(':', Rest);
    if (ColonPos > 1) and (ColonPos <= 10) then
    begin
      NumStr := Copy(Rest, 1, ColonPos - 1);
      System.Val(NumStr, ParsedLine, ErrCode);
      if (ErrCode = 0) and (ParsedLine >= 1) then
      begin
        ALine0 := ParsedLine - 1;
        ACleanMsg := Trim(Copy(Rest, ColonPos + 1, MaxInt));
        Exit(True);
      end;
    end;
    ACleanMsg := Trim(Rest);
    Result := True;
  end;
end;

function ValidateManifestTextForLsp(const AManifestPath, AText, AProfileName: string;
  out ADiagnostics: TLspDiagnosticArray): Boolean;
var
  ProjDir, EffProfile, CleanMsg: string;
  Parsed: TParsedManifest;
  Line0: Integer;
begin
  ADiagnostics := nil;
  ProjDir := ExcludeTrailingPathDelimiter(ExtractFileDir(ExpandFileName(AManifestPath)));
  EffProfile := Trim(AProfileName);
  if EffProfile = '' then
    EffProfile := 'debug';

  try
    Parsed := ParseManifestText(AText, AManifestPath, ProjDir);
    ResolveManifestConfig(Parsed, EffProfile, GetHostCpu, GetHostOs,
      (not ArtifactKindOf(Parsed.Kind).ProducesBinary) and Parsed.HasTest,
      ArtifactKindOf(Parsed.Kind).ProducesBinary);
    Result := True;
  except
    on E: Exception do
    begin
      ParseManifestExceptionLocation(AManifestPath, E.Message, Line0, CleanMsg);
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
  ManifestFile, EffProfile, CleanErr, FallbackHostVer, EntryFile, EffectiveCfg, CrossCfg, EnvSysroot, EffSysrootPath: string;
  Parsed: TParsedManifest;
  Manifest: TResolvedManifest;
  ForTestFlag, LoadedFromManifest, DummyAutoInstalled, UseCrossCompile, LinuxDepsOk: Boolean;
  ErrLine0: Integer;
  TargetOpts: TProjectTargetOptions;
  PkgOpts: TPackageResolveOptions;
  PkgRes: TPackageResolutionResult;
  Slot: TCacheSlot;
  Generated: TGeneratedFiles;
  ExtraUnitPaths: TStringArray;
  CrossPack: TInstalledTargetPack;
  CrossTools: TInstalledCrossTools;
  CrossSysroot: TInstalledTargetSysroot;
  CrossToolchain: TCrossToolchainContext;
  CrossMode: TCrossBuildMode;
begin
  AContext := Default(TNikWorkspaceContext);
  AWarningMsg := '';
  EffProfile := Trim(AProfileName);
  if EffProfile = '' then
    EffProfile := 'debug';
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

      ForTestFlag := AForTest or ((not ArtifactKindOf(Parsed.Kind).ProducesBinary) and Parsed.HasTest);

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
        AContext.TargetCpu, AContext.TargetOs, AContext.IsCrossBuild);
      AContext.TargetTriplet := LowerCase(AContext.TargetCpu + '-' + AContext.TargetOs);
      AContext.TestRoots := TestDiscoveryRoots(AContext.ProjectDir, Manifest.Entry, Manifest.UnitPaths);

      if AForTest then
        Slot := csLspTest
      else
        Slot := csLspBuild;
      AContext.CacheSlot := ResolveCacheSlotPathsForTarget(AContext.ProjectDir, AContext.HostSdk.Manifest.SdkId,
        AContext.ProfileName, AContext.TargetTriplet, AContext.IsCrossBuild, Slot);
      // Before any path of the slot is used: another server on this checkout may hold it
      AContext.CacheLock := AcquireFreeSlot(AContext.CacheSlot);
      AContext.CacheDir := AContext.CacheSlot.SlotDir;

      // The generated unit 'nikmanifest' (never the Windows resource) keeps 'uses nikmanifest' resolvable
      ExtraUnitPaths := nil;
      try
        Generated := GenerateNikManifestUnit(Manifest, AContext.HostSdk, AContext.TargetOs, AContext.TargetTriplet,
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
          AContext.TargetCpu, AContext.TargetOs,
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

      UseCrossCompile := False;
      CrossTools := Default(TInstalledCrossTools);
      CrossSysroot := Default(TInstalledTargetSysroot);
      CrossToolchain := Default(TCrossToolchainContext);
      EffSysrootPath := '';
      EffectiveCfg := ResolveSdkFpcCfgPath(AContext.HostSdk);
      if AContext.IsCrossBuild then
      begin
        CrossPack := Default(TInstalledTargetPack);
        if TryFindInstalledTargetPack(ListInstalledTargetPacks, AContext.HostSdk.Manifest.FpcVersion,
             AContext.HostSdk.Manifest.GitCommit, AContext.TargetTriplet, CrossPack) then
        begin
          LinuxDepsOk := True;
          CrossMode := ClassifyCrossBuild(AContext.HostSdk.Manifest.HostCpu,
            AContext.HostSdk.Manifest.HostOs, AContext.TargetCpu, AContext.TargetOs);
          if CrossMode = cbmCrossLinuxBinutils then
          begin
            if TryFindInstalledCrossTools(ListInstalledCrossTools,
                 AContext.HostSdk.Manifest.HostTriplet, 'linux', AContext.TargetTriplet, CrossTools) then
            begin
              CrossToolchain.HasCrossTools := True;
              CrossToolchain.CrossTools := CrossTools;
            end
            else
            begin
              LinuxDepsOk := False;
              if AWarningMsg = '' then
                AWarningMsg := Format(
                  'Linux cross-tools pack for host ''%s'' is not installed locally (run ''nik sdk install --tools linux'' or ''nik build'').',
                  [AContext.HostSdk.Manifest.HostTriplet]);
            end;

            if LinuxDepsOk then
            begin
              EnvSysroot := Trim(GetEnvironmentVariable(ENV_SYSROOT));
              if EnvSysroot <> '' then
              begin
                if DirectoryExists(EnvSysroot) then
                begin
                  CrossToolchain.SysrootPathOverride := EnvSysroot;
                  EffSysrootPath := EnvSysroot;
                end
                else
                begin
                  LinuxDepsOk := False;
                  if AWarningMsg = '' then
                    AWarningMsg := Format('Linux target sysroot directory in %s does not exist: %s',
                      [ENV_SYSROOT, EnvSysroot]);
                end;
              end
              else if TryFindInstalledTargetSysroot(ListInstalledTargetSysroots,
                        AContext.TargetTriplet, CrossSysroot) then
              begin
                CrossToolchain.HasTargetSysroot := True;
                CrossToolchain.TargetSysroot := CrossSysroot;
                EffSysrootPath := ResolveTargetSysrootPaths(CrossSysroot).SysrootDir;
              end
              else
              begin
                LinuxDepsOk := False;
                if AWarningMsg = '' then
                  AWarningMsg := Format(
                    'Target sysroot ''%s'' is not installed locally (run ''nik sdk install --sysroot %s'' or ''nik build'').',
                    [AContext.TargetTriplet, AContext.TargetTriplet]);
              end;
            end;
          end;

          if LinuxDepsOk then
          begin
            CrossCfg := JoinPath(AContext.CacheSlot.GenDir, 'fpc-cross-' + AContext.TargetTriplet + '.cfg');
            EffectiveCfg := GenerateCrossFpcCfg(AContext.HostSdk, CrossPack, AContext.TargetCpu,
              AContext.TargetOs, CrossCfg, CrossToolchain);
            UseCrossCompile := True;
          end;
        end
        else if AWarningMsg = '' then
          AWarningMsg := Format(
            'Cross target pack ''%s'' for Free Pascal %s is not installed locally (run ''nik sdk install %s --target %s'' or ''nik build'').',
            [AContext.TargetTriplet, AContext.HostSdk.Manifest.FpcVersion, AContext.HostSdk.Manifest.FpcVersion, AContext.TargetTriplet]);
      end;

      if UseCrossCompile then
      begin
        AContext.CompileSpec := BuildCompileSpecFromManifest(Manifest, AContext.HostSdk,
          EffectiveCfg, PkgRes, cakCheckOnly, False, ExtraUnitPaths,
          AContext.TargetCpu, AContext.TargetOs, True);
        if CrossToolchain.HasCrossTools then
          AContext.CompileSpec.CrossToolsId := CrossTools.Manifest.ToolsId;
        AContext.CompileSpec.SysrootPath := EffSysrootPath;
      end
      else
        AContext.CompileSpec := BuildCompileSpecFromManifest(Manifest, AContext.HostSdk,
          EffectiveCfg, PkgRes, cakCheckOnly, False, ExtraUnitPaths);
      AContext.CompileSpec.UnitOutputDir := AContext.CacheSlot.UnitsDir;
      AContext.ConfigFingerprint := ComputeLspCacheFingerprint(AContext.CompileSpec);

      LoadedFromManifest := True;
    except
      on E: Exception do
      begin
        ParseManifestExceptionLocation(AContext.ManifestPath, E.Message, ErrLine0, CleanErr);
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

function SpawnCompilerProcess(const ACompilerBin, ASdkBinDir, AWorkDir: string;
  const AArgs: TStringArray): TProcess;
var
  I, EnvCount, EqPos: Integer;
  Entry, Key, CurPath, Sep: string;
  PathUpdated: Boolean;
begin
  {$IFDEF WINDOWS}
  Sep := ';';
  {$ELSE}
  Sep := ':';
  {$ENDIF}

  Result := TProcess.Create(nil);
  try
    Result.Executable := ACompilerBin;
    Result.CurrentDirectory := AWorkDir;
    for I := 0 to High(AArgs) do
      AddFpcProcessArgument(Result, AArgs[I]);

    PathUpdated := False;
    EnvCount := GetEnvironmentVariableCount;
    for I := 1 to EnvCount do
    begin
      Entry := GetEnvironmentString(I);
      if Entry = '' then
        Continue;
      if Entry[1] = '=' then
      begin
        Result.Environment.Add(Entry);
        Continue;
      end;
      EqPos := Pos('=', Entry);
      if EqPos > 1 then
      begin
        Key := Copy(Entry, 1, EqPos - 1);
        if SameText(Key, 'PATH') then
        begin
          CurPath := Copy(Entry, EqPos + 1, MaxInt);
          if CurPath <> '' then
            Result.Environment.Add(Key + '=' + ASdkBinDir + Sep + CurPath)
          else
            Result.Environment.Add(Key + '=' + ASdkBinDir);
          PathUpdated := True;
          Continue;
        end;
      end;
      Result.Environment.Add(Entry);
    end;
    if not PathUpdated then
      Result.Environment.Add('PATH=' + ASdkBinDir);

    Result.Options := [poUsePipes, poStderrToOutPut, poNoConsole];
    Result.Execute;
  except
    FreeAndNil(Result);
    raise;
  end;
end;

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
  const AOverlayEntries: TNikOverlayFileEntryArray; AProc: TProcess);
begin
  inherited Create;
  FOwnerKey := AOwnerKey;
  FOwnerUri := AOwnerUri;
  FOwnerFilePath := AOwnerFilePath;
  FProjectDir := AProjectDir;
  FOverlayEntries := AOverlayEntries;
  FProc := AProc;
  FOutStream := TMemoryStream.Create;
end;

destructor TNikAsyncCompilerCheck.Destroy;
begin
  Abort;
  FreeAndNil(FProc);
  FreeAndNil(FOutStream);
  inherited Destroy;
end;

procedure TNikAsyncCompilerCheck.DrainAvailableOutput;
var
  Buf: array[0..4095] of Byte;
  BytesRead: LongInt;
begin
  if (FProc = nil) or (FProc.Output = nil) then
    Exit;

  while FProc.Output.NumBytesAvailable > 0 do
  begin
    BytesRead := FProc.Output.Read(Buf[0], SizeOf(Buf));
    if BytesRead > 0 then
      FOutStream.WriteBuffer(Buf[0], BytesRead)
    else
      Break;
  end;
end;

function TNikAsyncCompilerCheck.PollFinished: Boolean;
var
  Buf: array[0..4095] of Byte;
  BytesRead: LongInt;
begin
  if FProc = nil then
    Exit(True);

  DrainAvailableOutput;
  if FProc.Running then
    Exit(False);

  // Process has exited: drain any final buffered bytes from stdout/stderr pipe
  if FProc.Output <> nil then
  begin
    repeat
      BytesRead := FProc.Output.Read(Buf[0], SizeOf(Buf));
      if BytesRead > 0 then
        FOutStream.WriteBuffer(Buf[0], BytesRead);
    until BytesRead <= 0;
  end;
  Result := True;
end;

procedure TNikAsyncCompilerCheck.Abort;
begin
  if (FProc <> nil) and FProc.Running then
  begin
    try
      FProc.Terminate(0);
    except
      // Ignore termination errors if child already exited concurrently
    end;
  end;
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
  RawBytes: RawByteString;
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

  RawBytes := '';
  SetLength(RawBytes, FOutStream.Size);
  if FOutStream.Size > 0 then
  begin
    FOutStream.Position := 0;
    FOutStream.ReadBuffer(RawBytes[1], FOutStream.Size);
  end;
  RawOut := string(RawBytes);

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
  Proc: TProcess;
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
  if (ActiveOrigPath <> '') and IsCompilableMainOrUnitExt(ActiveOrigPath) then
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

  Proc := SpawnCompilerProcess(
    AContext.CompileSpec.CompilerBinary, AContext.CompileSpec.CompilerBinDir, AContext.ProjectDir, Args
  );
  Result := TNikAsyncCompilerCheck.Create(
    OwnerKey, EffectiveOwnerUri, ActiveOrigPath, AContext.ProjectDir, OverlayEntries, Proc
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

  AssembleCompilerArgs(Spec, Result);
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
  Proc: TProcess;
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
  Proc := SpawnCompilerProcess(Context.CompileSpec.CompilerBinary, Context.CompileSpec.CompilerBinDir,
    Context.ProjectDir, Args);
  Result := TNikAsyncCompilerCheck.Create(LspProjectCheckOwnerKey, '', Target.EntryPath, Context.ProjectDir,
    OverlayEntries, Proc);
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
  AssembleCompilerArgs(Spec, Args);
  // Dialect, defines and search paths; CodeTools reads fpc.cfg itself and compiles nothing
  for I := 0 to High(Args) do
    if FpcArgIsCodeToolsRelevant(Args[I]) then
      AppendArg(Result, Args[I]);
end;

end.
