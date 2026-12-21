unit nik.lsp.workspace;

{ The workspace of the language server: what nik.yaml, the installed SDK, the packages and the cache give for the
  checks and for CodeTools, resolved like 'nik build' / 'nik test' but offline and without installing. }

interface

uses
  SysUtils,
  nik.types, nik.platform, nik.fs, nik.sdk.component.compiler, nik.cache, nik.manifest.types,
  nik.compiler.types, nik.pkg.types, nik.protocol.rpc.lsp.types;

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
    // True when nik.yaml lists search-path patterns: a new or removed directory changes UnitDirs
    HasPathPatterns: Boolean;
    // The packages of the project, resolved offline from the cache and local paths
    Packages: TPackageResolutionResult;

    { Whether the compiler of the project is installed. }
    function HasCompiler: Boolean;
    { Where the overlay copies of the open documents go ('' without a cache directory). }
    function OverlayDir: string;
    { The unit directory of the project check, next to the one of the document checks: units a document check
      compiled would not be compiled (and reported) by the project check. }
    function ProjectCheckCacheDir: string;
    { Empties the unit cache of the checks when the compiler arguments changed since it was filled. }
    procedure EnsureFreshCache;
    { Free Pascal options CodeTools evaluates for the workspace (dialect, defines, search paths), taken from the
      compiler arguments of the check. }
    function CodeToolsFpcOptions: TStringArray;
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

implementation

uses
  nik.host, nik.paths, nik.process.fpc, nik.compiler, nik.sdk.resolve, nik.cross,
  nik.test.discovery, nik.manifest.io, nik.manifest.resolve, nik.manifest.kind, nik.project, nik.gen,
  nik.lsp.manifest.diagnostics, nik.pkg.resolve, nik.fpc.catalog,
  nik.protocol.rpc.uri, nik.protocol.rpc.lsp.documents;

function ComputeLspCacheFingerprint(const ASpec: TCompileSpec): string;
var
  Prepared: TPreparedCompile;
begin
  Prepared := Default(TPreparedCompile);
  Prepared.Spec := ASpec;
  Prepared.CompilerArgs := TFpcClient.BuildArgs(Prepared.Spec);
  Result := ComputeCompileCacheFingerprint(Prepared);
end;

{ TNikWorkspaceContext }

function TNikWorkspaceContext.HasCompiler: Boolean;
begin
  Result := (CompileSpec.CompilerBinary <> '') and FileExists(CompileSpec.CompilerBinary);
end;

function TNikWorkspaceContext.OverlayDir: string;
begin
  Result := CacheSlot.OverlayDir;
  if (Result = '') and (CacheDir <> '') then
    Result := JoinPath(CacheDir, 'overlay');
end;

function TNikWorkspaceContext.ProjectCheckCacheDir: string;
begin
  Result := CacheSlot.ProjectCheckDir;
  if Result = '' then
    Result := JoinPath(CacheDir, 'project');
end;

procedure TNikWorkspaceContext.EnsureFreshCache;
var
  UnitsDir, ExpectedFp: string;
begin
  UnitsDir := CacheSlot.UnitsDir;
  if UnitsDir = '' then
    UnitsDir := CacheDir;
  if UnitsDir = '' then
    Exit;

  ExpectedFp := ConfigFingerprint;
  if ExpectedFp = '' then
    ExpectedFp := ComputeLspCacheFingerprint(CompileSpec);

  EnsureUnitCacheFingerprint(UnitsDir, ExpectedFp, False);
  TouchCacheSlotUsed(CacheSlot);
end;

function TNikWorkspaceContext.CodeToolsFpcOptions: TStringArray;
var
  Spec: TCompileSpec;
  Args: TStringArray;
  I: Integer;
begin
  Result := nil;
  Spec := CompileSpec;
  Spec.EntryPath := '';
  Args := TFpcClient.BuildArgs(Spec);
  // Dialect, defines and search paths; CodeTools reads fpc.cfg itself and compiles nothing
  for I := 0 to High(Args) do
    if FpcArgIsCodeToolsRelevant(Args[I]) then
      AppendArg(Result, Args[I]);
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
      AContext.HasPathPatterns := Manifest.HasPathPatterns;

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
            'Uncached dependencies (%s) — run `nik pkg fetch` or `nik build` to populate ~/.nikrun/cache/pkg.',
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
        EffectiveCfg := GenerateCrossSetupFpcCfg(AContext.HostSdk, Cross, AContext.Target,
          AContext.CacheSlot.GenDir);
        AContext.CompileSpec := BuildCompileSpecFromManifest(Manifest, AContext.HostSdk,
          EffectiveCfg, PkgRes, cakCheckOnly, False, ExtraUnitPaths,
          AContext.Target, True);
        ApplyCrossSetup(AContext.CompileSpec, Cross);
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
      AWarningMsg := 'No nik.yaml found in workspace (run `nik init` to configure toolchain and build settings).';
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
function TryFindInstalledSdkOffline(const Resolved: TResolvedManifest;
  out Sdk: TInstalledCompiler): Boolean;
var
  EffFpcSpec: string;
begin
  Sdk := Default(TInstalledCompiler);
  EffFpcSpec := Trim(Resolved.FpcSpec);
  if (EffFpcSpec = '') and (not TryDetectInstalledHostVersion(EffFpcSpec)) then
    Exit(False);
  Result := TryFindInstalledProjectSdk(EffFpcSpec, Resolved.TargetSpec, Sdk);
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
     TryFindInstalledSdkOffline(Resolved, Context.HostSdk) and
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
  Context.HasPathPatterns := Resolved.HasPathPatterns;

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

end.
