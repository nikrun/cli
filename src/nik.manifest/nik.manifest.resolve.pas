unit nik.manifest.resolve;

interface

uses
  SysUtils, nik.platform, nik.manifest.types;

{ Target triplet ('native' or <cpu>-<os>) from the base, test (ForTest) and profile overlays. It selects the
  SDK before the targets overlays can be matched, so those cannot set 'toolchain.target'. }
function ResolveEffectiveTargetSpec(const Manifest: TParsedManifest;
  const ProfileName: string; ForTest: Boolean): string;

function ResolveManifestConfig(const AManifest: TParsedManifest;
  const AProfileName: string; Target: TPlatform;
  AForTest: Boolean = False;
  ARequireEntry: Boolean = True;
  ARequireToolchain: Boolean = True): TResolvedManifest;

function ResolveManifestProfile(const AManifest: TParsedManifest;
  const AProfileName: string): TResolvedManifest; overload;
function ResolveManifestProfile(const AManifest: TParsedManifest;
  const AProfileName: string;
  Target: TPlatform): TResolvedManifest; overload;

{ True when a 'targets.<selector>' key applies to Target (case-insensitive, aliases normalized). }
function TargetSelectorMatches(const Selector: string; Target: TPlatform): Boolean;

{ Checks every resolved project search directory against Manifest.ProjectDir: raises ENikError when an
  entry points to a file instead of a directory or when a unit exists twice in the unit directories and one of
  them came from a pattern; appends a warning for each missing directory and the warnings of the pattern
  expansion (PathPatternWarnings). }
procedure ValidateManifestSearchPaths(const Manifest: TResolvedManifest; var Warnings: TStringArray);

implementation

uses
  nik.types, nik.paths, nik.paths.patterns, nik.manifest.kind, nik.fpc.catalog, nik.compiler.types;

const
  // Paths in lists are compared without case where the file system does so (Windows)
  PathsIgnoreCase = {$IFDEF WINDOWS}True{$ELSE}False{$ENDIF};

procedure MergeAdditiveList(var ATarget: TStringArray; const ASource: TStringArray;
  ACaseInsensitive: Boolean);
var
  I, StartIdx: Integer;
begin
  StartIdx := 0;
  if (Length(ASource) > 0) and SameText(ASource[0], '$reset') then
  begin
    ATarget := nil;
    StartIdx := 1;
  end;
  for I := StartIdx to High(ASource) do
    AppendUniqueString(ATarget, ASource[I], ACaseInsensitive);
end;

// Argument lists keep every item (and its order): '-framework Cocoa -framework AppKit' needs both flags.
procedure MergeArgumentList(var Target: TStringArray; const Source: TStringArray);
var
  I, StartIdx, N: Integer;
begin
  StartIdx := 0;
  if (Length(Source) > 0) and SameText(Source[0], '$reset') then
  begin
    Target := nil;
    StartIdx := 1;
  end;
  for I := StartIdx to High(Source) do
  begin
    N := Length(Target);
    SetLength(Target, N + 1);
    Target[N] := Source[I];
  end;
end;

procedure MergeDependencies(var ATarget: TDependencySpecArray; const ASource: TDependencySpecArray);
var
  I, J, N: Integer;
  Replaced: Boolean;
begin
  for I := 0 to High(ASource) do
  begin
    Replaced := False;
    for J := 0 to High(ATarget) do
      if SameText(ATarget[J].Name, ASource[I].Name) then
      begin
        ATarget[J] := ASource[I];
        Replaced := True;
        Break;
      end;
    if not Replaced then
    begin
      N := Length(ATarget);
      SetLength(ATarget, N + 1);
      ATarget[N] := ASource[I];
    end;
  end;
end;

procedure ApplyOptStr(AHas: Boolean; const ASrc: string; var ADst: string);
begin
  if AHas then
    ADst := ASrc;
end;

procedure ApplyOptBool(AHas: Boolean; ASrc: Boolean; var ADst: Boolean);
begin
  if AHas then
    ADst := ASrc;
end;

procedure ApplyOptTrackedBool(AHas: Boolean; ASrc: Boolean; var ADstHas, ADst: Boolean);
begin
  if AHas then
  begin
    ADstHas := True;
    ADst := ASrc;
  end;
end;

// 'none' switches off every check listed so far; '$reset' (first item) also clears the inherited ones.
procedure MergeChecksList(var Target: TStringArray; const Source: TStringArray);
var
  I, StartIdx: Integer;
begin
  StartIdx := 0;
  if (Length(Source) > 0) and SameText(Source[0], '$reset') then
  begin
    Target := nil;
    StartIdx := 1;
  end;
  for I := StartIdx to High(Source) do
    if SameText(Source[I], 'none') then
      Target := nil
    else
      AppendUniqueString(Target, LowerCase(Source[I]), True);
end;

procedure ApplyOptList(AHas: Boolean; const ASrc: TStringArray;
  var ADst: TStringArray; ACaseInsensitive: Boolean);
begin
  if AHas then
    MergeAdditiveList(ADst, ASrc, ACaseInsensitive);
end;

procedure ApplyOptArgList(HasValue: Boolean; const Source: TStringArray; var Target: TStringArray);
begin
  if HasValue then
    MergeArgumentList(Target, Source);
end;

procedure ApplyWindowsOverlay(var AConfig: TResolvedWindows; const AOverlay: TWindowsOverlay);
begin
  if not AOverlay.Present then
    Exit;
  AConfig.Present := True;

  ApplyOptStr(AOverlay.HasIcon, AOverlay.Icon, AConfig.Icon);
  ApplyOptStr(AOverlay.HasVersion, AOverlay.Version, AConfig.Version);

  ApplyOptStr(AOverlay.Info.HasCompany, AOverlay.Info.Company, AConfig.Company);
  ApplyOptStr(AOverlay.Info.HasProduct, AOverlay.Info.Product, AConfig.Product);
  ApplyOptStr(AOverlay.Info.HasDescription, AOverlay.Info.Description, AConfig.Description);
  ApplyOptStr(AOverlay.Info.HasCopyright, AOverlay.Info.Copyright, AConfig.Copyright);
  ApplyOptStr(AOverlay.Info.HasComments, AOverlay.Info.Comments, AConfig.Comments);
  ApplyOptStr(AOverlay.Info.HasInternalName, AOverlay.Info.InternalName, AConfig.InternalName);
  ApplyOptStr(AOverlay.Info.HasOriginalFilename, AOverlay.Info.OriginalFilename, AConfig.OriginalFilename);
  ApplyOptList(AOverlay.Info.HasFlags, AOverlay.Info.Flags, AConfig.Flags, True);

  if AOverlay.Manifest.Present then
    AConfig.HasManifest := True;
  ApplyOptStr(AOverlay.Manifest.HasExecutionLevel, AOverlay.Manifest.ExecutionLevel, AConfig.ExecutionLevel);
  ApplyOptStr(AOverlay.Manifest.HasDpiAwareness, AOverlay.Manifest.DpiAwareness, AConfig.DpiAwareness);
  ApplyOptTrackedBool(AOverlay.Manifest.HasLongPaths, AOverlay.Manifest.LongPaths,
    AConfig.HasLongPaths, AConfig.LongPaths);
  ApplyOptTrackedBool(AOverlay.Manifest.HasUtf8, AOverlay.Manifest.Utf8, AConfig.HasUtf8, AConfig.Utf8);
  ApplyOptList(AOverlay.Manifest.HasSupportedOS, AOverlay.Manifest.SupportedOS, AConfig.SupportedOS, True);
  ApplyOptStr(AOverlay.Manifest.HasManifestFile, AOverlay.Manifest.ManifestFile, AConfig.ManifestFile);

  ApplyOptList(AOverlay.HasResources, AOverlay.Resources, AConfig.Resources, PathsIgnoreCase);
end;

procedure ApplyOverlayToManifest(var AConfig: TResolvedManifest; const AOverlay: TManifestOverlay);
begin
  ApplyOptStr(AOverlay.HasName, AOverlay.Name, AConfig.ProjectName);
  ApplyOptStr(AOverlay.HasVersion, AOverlay.Version, AConfig.ProjectVersion);
  ApplyOptStr(AOverlay.HasDescription, AOverlay.Description, AConfig.Description);
  ApplyOptStr(AOverlay.HasLicense, AOverlay.License, AConfig.License);
  ApplyOptStr(AOverlay.HasRepository, AOverlay.Repository, AConfig.Repository);
  ApplyOptList(AOverlay.HasAuthors, AOverlay.Authors, AConfig.Authors, False);
  ApplyOptStr(AOverlay.HasEntry, AOverlay.Entry, AConfig.Entry);
  if AOverlay.HasOutput then
  begin
    AConfig.HasExplicitOutput := True;
    AConfig.Output := AOverlay.Output;
  end;

  if AOverlay.Toolchain.HasFpcVersion then
  begin
    AConfig.FpcSpec := AOverlay.Toolchain.FpcVersion;
    AConfig.FpcSpecLine := AOverlay.Toolchain.FpcVersionLine;
  end;
  if AOverlay.Toolchain.HasTarget then
  begin
    AConfig.TargetSpec := AOverlay.Toolchain.Target;
    AConfig.TargetSpecLine := AOverlay.Toolchain.TargetLine;
  end;

  ApplyOptStr(AOverlay.Build.HasMode, AOverlay.Build.Mode, AConfig.Build.Mode);
  ApplyOptBool(AOverlay.Build.HasLongStrings, AOverlay.Build.LongStrings, AConfig.Build.LongStrings);
  ApplyOptTrackedBool(AOverlay.Build.HasCOperators, AOverlay.Build.COperators,
    AConfig.Build.HasCOperators, AConfig.Build.COperators);
  ApplyOptTrackedBool(AOverlay.Build.HasInline, AOverlay.Build.Inline,
    AConfig.Build.HasInline, AConfig.Build.Inline);
  ApplyOptList(AOverlay.Build.HasModeSwitches, AOverlay.Build.ModeSwitches, AConfig.Build.ModeSwitches, True);

  if AOverlay.Build.HasSubsystem then
  begin
    AConfig.Build.HasSubsystem := True;
    AConfig.Build.Subsystem := AOverlay.Build.Subsystem;
  end;
  if AOverlay.Build.HasPic then
    AConfig.Build.Pic := AOverlay.Build.Pic;
  ApplyOptStr(AOverlay.Build.HasCpuType, AOverlay.Build.CpuType, AConfig.Build.CpuType);
  ApplyOptStr(AOverlay.Build.HasFpuType, AOverlay.Build.FpuType, AConfig.Build.FpuType);
  if AOverlay.Build.HasStackSize then
    AConfig.Build.StackSize := AOverlay.Build.StackSize;

  ApplyOptList(AOverlay.Build.HasUnitPaths, AOverlay.Build.UnitPaths, AConfig.UnitPaths, PathsIgnoreCase);
  ApplyOptList(AOverlay.Build.HasIncludePaths, AOverlay.Build.IncludePaths, AConfig.IncludePaths,
    PathsIgnoreCase);
  ApplyOptBool(AOverlay.Build.HasIncludePathsFromUnitPaths, AOverlay.Build.IncludePathsFromUnitPaths,
    AConfig.IncludePathsFromUnitPaths);
  ApplyOptList(AOverlay.Build.HasLibraryPaths, AOverlay.Build.LibraryPaths, AConfig.LibraryPaths,
    PathsIgnoreCase);
  ApplyOptList(AOverlay.Build.HasObjectPaths, AOverlay.Build.ObjectPaths, AConfig.ObjectPaths,
    PathsIgnoreCase);
  ApplyOptList(AOverlay.Build.HasResourcePaths, AOverlay.Build.ResourcePaths, AConfig.ResourcePaths,
    PathsIgnoreCase);
  ApplyOptList(AOverlay.Build.HasExcludePaths, AOverlay.Build.ExcludePaths, AConfig.ExcludePaths,
    PathsIgnoreCase);

  ApplyOptList(AOverlay.Build.HasDefines, AOverlay.Build.Defines, AConfig.Build.Defines, True);
  ApplyOptList(AOverlay.Build.HasUndefines, AOverlay.Build.Undefines, AConfig.Build.Undefines, True);

  ApplyOptStr(AOverlay.Build.HasDebugInfo, AOverlay.Build.DebugInfo, AConfig.Build.DebugInfo);
  ApplyOptBool(AOverlay.Build.HasHeaptrc, AOverlay.Build.Heaptrc, AConfig.Build.Heaptrc);
  ApplyOptTrackedBool(AOverlay.Build.HasAssertions, AOverlay.Build.Assertions,
    AConfig.Build.HasAssertions, AConfig.Build.Assertions);
  if AOverlay.Build.HasChecks then
  begin
    AConfig.Build.HasExplicitChecks := True;
    MergeChecksList(AConfig.Build.Checks, AOverlay.Build.Checks);
  end;

  ApplyOptBool(AOverlay.Build.Warnings.HasAsErrors, AOverlay.Build.Warnings.AsErrors,
    AConfig.Build.Warnings.AsErrors);
  ApplyOptTrackedBool(AOverlay.Build.Warnings.HasHints, AOverlay.Build.Warnings.Hints,
    AConfig.Build.Warnings.HasHints, AConfig.Build.Warnings.Hints);
  ApplyOptBool(AOverlay.Build.Warnings.HasNotes, AOverlay.Build.Warnings.Notes, AConfig.Build.Warnings.Notes);
  ApplyOptList(AOverlay.Build.Warnings.HasSuppress, AOverlay.Build.Warnings.Suppress,
    AConfig.Build.Warnings.Suppress, True);

  if AOverlay.Build.HasOptimization then
  begin
    AConfig.Build.HasOptimization := True;
    AConfig.Build.Optimization := AOverlay.Build.Optimization;
  end;
  ApplyOptTrackedBool(AOverlay.Build.HasSmartLink, AOverlay.Build.SmartLink,
    AConfig.Build.HasSmartLink, AConfig.Build.SmartLink);
  ApplyOptTrackedBool(AOverlay.Build.HasStripSymbols, AOverlay.Build.StripSymbols,
    AConfig.Build.HasStripSymbols, AConfig.Build.StripSymbols);
  ApplyOptList(AOverlay.Build.HasLinkLibraries, AOverlay.Build.LinkLibraries, AConfig.LinkLibraries, False);
  ApplyOptArgList(AOverlay.Build.HasLinkerArgs, AOverlay.Build.LinkerArgs, AConfig.Build.LinkerArgs);
  ApplyOptArgList(AOverlay.Build.HasFpcArgs, AOverlay.Build.FpcArgs, AConfig.Build.FpcArgs);

  ApplyWindowsOverlay(AConfig.Windows, AOverlay.Windows);

  if AOverlay.HasDependencies then
    MergeDependencies(AConfig.Dependencies, AOverlay.Dependencies);
end;

function FindProfileOverlayIndex(const AManifest: TParsedManifest;
  const AProfileName: string; out AResolvedProfileName: string): Integer;
var
  EffProfile, AvailList: string;
  I: Integer;
begin
  EffProfile := Trim(AProfileName);
  if EffProfile = '' then
    EffProfile := DefaultProfileName;
  AResolvedProfileName := EffProfile;

  for I := 0 to High(AManifest.Profiles) do
    if AManifest.Profiles[I].Name = EffProfile then
      Exit(I);

  for I := 0 to High(AManifest.Profiles) do
    if SameText(AManifest.Profiles[I].Name, EffProfile) then
    begin
      AResolvedProfileName := AManifest.Profiles[I].Name;
      Exit(I);
    end;

  // The built-in profiles by their own name
  if IsBuiltInProfileName(EffProfile) then
    AResolvedProfileName := LowerCase(EffProfile)
  else
  begin
    AvailList := string.Join(', ', BuiltInProfileNames);
    for I := 0 to High(AManifest.Profiles) do
      if not IsBuiltInProfileName(AManifest.Profiles[I].Name) then
        AvailList := AvailList + ', ' + AManifest.Profiles[I].Name;
    RaiseSourceError(AManifest.ManifestPath, AManifest.RootLine,
      'Profile `%s` is not defined in `%s.profiles` (available: %s).',
      [EffProfile, ArtifactKindOf(AManifest.Kind).Name, AvailList]);
  end;

  Result := -1;
end;

// Target names are canonical (lower case, triplet aliases resolved) and unique, see ParseTargetsSection.
procedure ApplyNamedTargetIfPresent(var AConfig: TResolvedManifest;
  const ATargets: TNamedOverlayArray; const ASelector: string);
var
  I: Integer;
begin
  if ASelector = '' then
    Exit;
  for I := 0 to High(ATargets) do
    if ATargets[I].Name = ASelector then
    begin
      ApplyOverlayToManifest(AConfig, ATargets[I].Overlay);
      Exit;
    end;
end;

{$push}{$warn 6018 off}
procedure ApplyMatchingTargetOverlays(var AConfig: TResolvedManifest;
  const ATargets: TNamedOverlayArray; Target: TPlatform);
begin
  if Length(ATargets) = 0 then
    Exit;

  // 1-2. OS family, OS name & friendly aliases
  case Target.Os of
    osWin64:
      begin
        ApplyNamedTargetIfPresent(AConfig, ATargets, OsAliasWindows);
        ApplyNamedTargetIfPresent(AConfig, ATargets, OsName(osWin64));
      end;
    osLinux:
      begin
        ApplyNamedTargetIfPresent(AConfig, ATargets, OsFamilyUnix);
        ApplyNamedTargetIfPresent(AConfig, ATargets, OsName(osLinux));
      end;
    osDarwin:
      begin
        ApplyNamedTargetIfPresent(AConfig, ATargets, OsFamilyUnix);
        ApplyNamedTargetIfPresent(AConfig, ATargets, OsAliasMacOs);
        ApplyNamedTargetIfPresent(AConfig, ATargets, OsName(osDarwin));
      end;
    osUnknown:
      ;
  else
    raise ENikError.CreateFmt('Unsupported TOs ordinal: %d', [Ord(Target.Os)]);
  end;

  // 3. CPU architecture
  if Target.CpuArch <> caUnknown then
    ApplyNamedTargetIfPresent(AConfig, ATargets, Target.CpuArchName);

  // 4. Exact <cpu>-<os> triplet
  if Target.IsKnown then
    ApplyNamedTargetIfPresent(AConfig, ATargets, Target.Triplet);
end;
{$pop}

{ Replaces the patterns of every search-path list with the directories they match below ProjectDir, applies
  ExcludePaths and records the warnings: a pattern that matches no directory, an exclusion that leaves out
  nothing, and a literal entry inside an excluded directory, which stays. }
procedure ExpandManifestSearchPaths(var Manifest: TResolvedManifest);
var
  Excluded: array of Integer;
  I: Integer;

  procedure ExpandList(const FieldName: string; var Paths: TStringArray; IsUnitPaths: Boolean);
  var
    Exp: TSearchPathExpansion;
    K: Integer;
  begin
    Exp := ExpandSearchPaths(Manifest.ProjectDir, Paths, Manifest.ExcludePaths);
    for K := 0 to High(Paths) do
      if IsSearchPathPattern(Paths[K]) then
        Manifest.HasPathPatterns := True;
    for K := 0 to High(Paths) do
      if IsSearchPathPattern(Paths[K]) and (Exp.Matches[K] = 0) then
        AppendUniqueString(Manifest.PathPatternWarnings,
          Format('Pattern `%s` in `%s` matches no directory.', [Trim(Paths[K]), FieldName]), False);
    for K := 0 to High(Exp.Excluded) do
      Inc(Excluded[K], Exp.Excluded[K]);
    for K := 0 to High(Exp.CoveredLiterals) do
      AppendUniqueString(Manifest.PathPatternWarnings,
        Format('Search path `%s` in `%s` lies in a directory that `excludePaths` leaves out; it stays, because ' +
          'it is written without a wildcard.', [Exp.CoveredLiterals[K], FieldName]), False);
    if IsUnitPaths then
      for K := 0 to High(Exp.Paths) do
        if Exp.FromPattern[K] then
          AppendUniqueString(Manifest.PatternUnitPaths, Exp.Paths[K], PathsIgnoreCase);
    Paths := Exp.Paths;
  end;

begin
  Excluded := nil;
  SetLength(Excluded, Length(Manifest.ExcludePaths));
  Manifest.HasPathPatterns := Length(Manifest.ExcludePaths) > 0;
  ExpandList('unitPaths', Manifest.UnitPaths, True);
  ExpandList('includePaths', Manifest.IncludePaths, False);
  ExpandList('libraryPaths', Manifest.LibraryPaths, False);
  ExpandList('objectPaths', Manifest.ObjectPaths, False);
  ExpandList('resourcePaths', Manifest.ResourcePaths, False);
  for I := 0 to High(Manifest.ExcludePaths) do
    if Excluded[I] = 0 then
      AppendUniqueString(Manifest.PathPatternWarnings,
        Format('Entry `%s` in `excludePaths` leaves out no directory found by a pattern.',
          [Trim(Manifest.ExcludePaths[I])]), False);
end;

function ResolveEffectiveTargetSpec(const Manifest: TParsedManifest;
  const ProfileName: string; ForTest: Boolean): string;
var
  ProfileIdx: Integer;
  ResolvedProfile: string;
begin
  Result := TargetNative;
  ProfileIdx := FindProfileOverlayIndex(Manifest, ProfileName, ResolvedProfile);
  ApplyOptStr(Manifest.Base.Toolchain.HasTarget, Manifest.Base.Toolchain.Target, Result);
  if ForTest and Manifest.HasTest then
    ApplyOptStr(Manifest.Test.Toolchain.HasTarget, Manifest.Test.Toolchain.Target, Result);
  if ProfileIdx >= 0 then
    ApplyOptStr(Manifest.Profiles[ProfileIdx].Overlay.Toolchain.HasTarget,
      Manifest.Profiles[ProfileIdx].Overlay.Toolchain.Target, Result);
end;

function ResolveManifestConfig(const AManifest: TParsedManifest;
  const AProfileName: string; Target: TPlatform;
  AForTest, ARequireEntry, ARequireToolchain: Boolean): TResolvedManifest;
var
  ProfileIdx: Integer;
  EffProfile: string;
  ExplicitIncludes: TStringArray;
  BuiltIn: TManifestOverlay;
begin
  Result := Default(TResolvedManifest);
  Result.ManifestPath := AManifest.ManifestPath;
  Result.ProjectDir := AManifest.ProjectDir;
  Result.Kind := AManifest.Kind;
  Result.ForTest := AForTest;

  ProfileIdx := FindProfileOverlayIndex(AManifest, AProfileName, EffProfile);
  Result.ProfileName := EffProfile;

  // 1. Sensible baseline defaults
  Result.ProjectName := ExtractFileName(ExcludeTrailingPathDelimiter(AManifest.ProjectDir));
  Result.ProjectVersion := DefaultProjectVersion;
  Result.TargetSpec := TargetNative;
  Result.Build.Mode := FpcModeInfo(fmObjFpc).Name;
  Result.Build.LongStrings := True;
  Result.IncludePathsFromUnitPaths := True;
  Result.Build.Subsystem := csConsole;
  Result.Build.Pic := cpmAuto;
  Result.Build.Warnings.Notes := True;
  Result.Build.Warnings.Hints := False;
  Result.Build.Warnings.AsErrors := False;

  BuiltIn := Default(TManifestOverlay);
  if TryGetBuiltInProfile(EffProfile, BuiltIn.Build) then
    ApplyOverlayToManifest(Result, BuiltIn);

  // 2. Apply base artifact configuration
  ApplyOverlayToManifest(Result, AManifest.Base);

  // 3. Apply test overlay when resolving test builds
  if AForTest then
  begin
    Result.Entry := '';
    Result.Output := '';
    if AManifest.HasTest then
      ApplyOverlayToManifest(Result, AManifest.Test);
  end;

  // 4. Apply platform/architecture targets overlays
  ApplyMatchingTargetOverlays(Result, AManifest.Targets, Target);

  // 5. Apply profile overlay
  if ProfileIdx >= 0 then
    ApplyOverlayToManifest(Result, AManifest.Profiles[ProfileIdx].Overlay);

  // Test builds keep the leak check and assertions on: base, targets and profiles describe the program
  // build, only 'test.build' switches them off.
  if AForTest then
  begin
    Result.Build.Heaptrc := True;
    Result.Build.HasAssertions := True;
    Result.Build.Assertions := True;
    if AManifest.HasTest then
    begin
      ApplyOptBool(AManifest.Test.Build.HasHeaptrc, AManifest.Test.Build.Heaptrc, Result.Build.Heaptrc);
      ApplyOptBool(AManifest.Test.Build.HasAssertions, AManifest.Test.Build.Assertions,
        Result.Build.Assertions);
    end;
  end;

  // 6. Replace the patterns of the search-path lists with their directories, without excludePaths
  ExpandManifestSearchPaths(Result);

  // 7. Expand includePathsFromUnitPaths (default true): unit paths first, then explicit include paths, deduplicated
  Result.HasExplicitIncludePaths := True;
  Result.ExplicitIncludePaths := Copy(Result.IncludePaths);
  if Result.IncludePathsFromUnitPaths then
  begin
    ExplicitIncludes := Result.IncludePaths;
    Result.IncludePaths := nil;
    MergeAdditiveList(Result.IncludePaths, Result.UnitPaths, PathsIgnoreCase);
    MergeAdditiveList(Result.IncludePaths, ExplicitIncludes, PathsIgnoreCase);
  end;

  // 8. Finalize names, entry & output validation
  if (Trim(Result.ProjectName) = '') and (Trim(Result.Entry) <> '') then
    Result.ProjectName := ChangeFileExt(ExtractFileName(NormalizeNativeSeparators(Result.Entry)), '');

  if AForTest then
  begin
    // The test entry is always the runner generated by 'nik test' (EntryOverride); the test binary
    // is written into the checkout-local test cache (see BuildCompileSpecFromManifest).
    Result.Entry := '';
    Result.Output := '';
  end
  else
    ArtifactKindOf(Result.Kind).FinalizeEntryAndOutput(Result, AManifest.ManifestPath, AManifest.RootLine,
      ARequireEntry);

  if (Result.Windows.ManifestFile <> '') and
     ((Result.Windows.ExecutionLevel <> '') or (Result.Windows.DpiAwareness <> '') or
      Result.Windows.HasLongPaths or Result.Windows.HasUtf8 or (Length(Result.Windows.SupportedOS) > 0)) then
    RaiseSourceError(AManifest.ManifestPath, AManifest.RootLine,
      '`windows.manifest.file` embeds a hand-written manifest and cannot be combined with other `windows.manifest` keys (check the targets and profile overlays).');

  if ARequireToolchain and ArtifactKindOf(Result.Kind).ProducesBinary and (Trim(Result.FpcSpec) = '') then
    RaiseSourceError(AManifest.ManifestPath, AManifest.RootLine,
      'Missing required `%s.toolchain.fpc` (e.g. `3.2.2` or `3.3.1`).',
      [ArtifactKindOf(Result.Kind).Name]);
end;

function ResolveManifestProfile(const AManifest: TParsedManifest;
  const AProfileName: string): TResolvedManifest;
begin
  Result := ResolveManifestProfile(AManifest, AProfileName, TPlatform.Unknown);
end;

function ResolveManifestProfile(const AManifest: TParsedManifest;
  const AProfileName: string;
  Target: TPlatform): TResolvedManifest;
begin
  Result := ResolveManifestConfig(AManifest, AProfileName, Target, False, True);
end;

function TargetSelectorMatches(const Selector: string; Target: TPlatform): Boolean;
var
  Canon: string;
begin
  Canon := LowerCase(ResolveTargetTripletAlias(Trim(Selector)));
  if Canon = '' then
    Exit(False);
  Result :=
    (Target.IsUnix and (Canon = OsFamilyUnix)) or
    (Target.IsWindows and ((Canon = OsAliasWindows) or (Canon = OsName(osWin64)))) or
    (Target.IsLinux and (Canon = OsName(osLinux))) or
    (Target.IsDarwin and ((Canon = OsAliasMacOs) or (Canon = OsName(osDarwin)))) or
    ((Target.CpuArch <> caUnknown) and (Canon = Target.CpuArchName)) or
    (Target.IsKnown and (Canon = Target.Triplet));
end;

{$push}{$warn 6018 off}
procedure CheckSearchPathList(const BaseDir, ManifestPath, FieldName: string;
  const Paths: TStringArray; var Warnings: TStringArray);
var
  I: Integer;
  Entry, Msg: string;
  Check: TSearchDirectoryCheck;
begin
  for I := 0 to High(Paths) do
  begin
    Entry := Trim(Paths[I]);
    if (Entry = '') or SameText(Entry, '$reset') then
      Continue;
    Check := InspectSearchDirectoryPath(BaseDir, Entry);
    case Check.Status of
      sdsOk:
        ;
      sdsMissing:
        begin
          Msg := FormatSearchDirectoryMessage(FieldName, Entry, Check);
          AppendUniqueString(Warnings, Msg, False);
        end;
      sdsNotDirectory:
        begin
          Msg := FormatSearchDirectoryMessage(FieldName, Entry, Check);
          if ManifestPath <> '' then
            raise ENikError.CreateFmt('%s: %s', [ManifestPath, Msg])
          else
            raise ENikError.Create(Msg);
        end;
    else
      raise ENikError.CreateFmt('Unsupported TSearchDirectoryStatus ordinal: %d', [Ord(Check.Status)]);
    end;
  end;
end;
{$pop}

procedure ValidateManifestSearchPaths(const Manifest: TResolvedManifest; var Warnings: TStringArray);
var
  Dirs: TStringArray;
  FromPattern: array of Boolean;
  I, J: Integer;
  PatternDir, Msg: string;
begin
  if (Trim(Manifest.ProjectDir) = '') or (not DirectoryExists(Manifest.ProjectDir)) then
    Exit;

  CheckSearchPathList(Manifest.ProjectDir, Manifest.ManifestPath, 'unitPaths', Manifest.UnitPaths, Warnings);
  if Manifest.HasExplicitIncludePaths then
    CheckSearchPathList(Manifest.ProjectDir, Manifest.ManifestPath, 'includePaths',
      Manifest.ExplicitIncludePaths, Warnings)
  else if not Manifest.IncludePathsFromUnitPaths then
    CheckSearchPathList(Manifest.ProjectDir, Manifest.ManifestPath, 'includePaths',
      Manifest.IncludePaths, Warnings);
  CheckSearchPathList(Manifest.ProjectDir, Manifest.ManifestPath, 'libraryPaths', Manifest.LibraryPaths, Warnings);
  CheckSearchPathList(Manifest.ProjectDir, Manifest.ManifestPath, 'objectPaths', Manifest.ObjectPaths, Warnings);
  CheckSearchPathList(Manifest.ProjectDir, Manifest.ManifestPath, 'resourcePaths', Manifest.ResourcePaths, Warnings);
  for I := 0 to High(Manifest.PathPatternWarnings) do
    AppendUniqueString(Warnings, Manifest.PathPatternWarnings[I], False);

  if Length(Manifest.PatternUnitPaths) = 0 then
    Exit;
  Dirs := Manifest.AbsUnitDirs;
  FromPattern := nil;
  SetLength(FromPattern, Length(Dirs));
  for I := 0 to High(Manifest.PatternUnitPaths) do
  begin
    PatternDir := ExcludeTrailingPathDelimiter(ResolveRelativePath(Manifest.ProjectDir, Manifest.PatternUnitPaths[I]));
    for J := 0 to High(Dirs) do
      if SamePathText(Dirs[J], PatternDir) then
        FromPattern[J] := True;
  end;
  Msg := FindDuplicatePatternUnit(Manifest.ProjectDir, 'unitPaths', Dirs, FromPattern);
  if Msg = '' then
    Exit;
  if Manifest.ManifestPath <> '' then
    raise ENikError.CreateFmt('%s: %s', [Manifest.ManifestPath, Msg]);
  raise ENikError.Create(Msg);
end;

end.
