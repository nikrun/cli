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
  entry points to a file instead of a directory, and appends a warning for each missing directory. }
procedure ValidateManifestSearchPaths(const Manifest: TResolvedManifest; var Warnings: TStringArray);

implementation

uses
  nik.types, nik.paths, nik.manifest.kind, nik.fpc.catalog;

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

  ApplyOptStr(AOverlay.Build.HasMode, AOverlay.Build.Mode, AConfig.Mode);
  ApplyOptBool(AOverlay.Build.HasLongStrings, AOverlay.Build.LongStrings, AConfig.LongStrings);
  ApplyOptTrackedBool(AOverlay.Build.HasCOperators, AOverlay.Build.COperators,
    AConfig.HasCOperators, AConfig.COperators);
  ApplyOptTrackedBool(AOverlay.Build.HasInline, AOverlay.Build.Inline,
    AConfig.HasInline, AConfig.Inline);
  ApplyOptList(AOverlay.Build.HasModeSwitches, AOverlay.Build.ModeSwitches, AConfig.ModeSwitches, True);

  if AOverlay.Build.HasSubsystem then
  begin
    AConfig.HasSubsystem := True;
    AConfig.Subsystem := AOverlay.Build.Subsystem;
  end;
  if AOverlay.Build.HasPic then
    AConfig.Pic := AOverlay.Build.Pic;
  ApplyOptStr(AOverlay.Build.HasCpuType, AOverlay.Build.CpuType, AConfig.CpuType);
  ApplyOptStr(AOverlay.Build.HasFpuType, AOverlay.Build.FpuType, AConfig.FpuType);
  if AOverlay.Build.HasStackSize then
    AConfig.StackSize := AOverlay.Build.StackSize;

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

  ApplyOptList(AOverlay.Build.HasDefines, AOverlay.Build.Defines, AConfig.Defines, True);
  ApplyOptList(AOverlay.Build.HasUndefines, AOverlay.Build.Undefines, AConfig.Undefines, True);

  ApplyOptStr(AOverlay.Build.HasDebugInfo, AOverlay.Build.DebugInfo, AConfig.DebugInfo);
  ApplyOptBool(AOverlay.Build.HasHeaptrc, AOverlay.Build.Heaptrc, AConfig.Heaptrc);
  ApplyOptTrackedBool(AOverlay.Build.HasAssertions, AOverlay.Build.Assertions,
    AConfig.HasAssertions, AConfig.Assertions);
  if AOverlay.Build.HasChecks then
  begin
    AConfig.HasExplicitChecks := True;
    MergeChecksList(AConfig.Checks, AOverlay.Build.Checks);
  end;

  ApplyOptBool(AOverlay.Build.Warnings.HasAsErrors, AOverlay.Build.Warnings.AsErrors, AConfig.Warnings.AsErrors);
  ApplyOptTrackedBool(AOverlay.Build.Warnings.HasHints, AOverlay.Build.Warnings.Hints,
    AConfig.Warnings.HasHints, AConfig.Warnings.Hints);
  ApplyOptBool(AOverlay.Build.Warnings.HasNotes, AOverlay.Build.Warnings.Notes, AConfig.Warnings.Notes);
  ApplyOptList(AOverlay.Build.Warnings.HasSuppress, AOverlay.Build.Warnings.Suppress,
    AConfig.Warnings.Suppress, True);

  if AOverlay.Build.HasOptimization then
  begin
    AConfig.HasOptimization := True;
    AConfig.Optimization := AOverlay.Build.Optimization;
  end;
  ApplyOptTrackedBool(AOverlay.Build.HasSmartLink, AOverlay.Build.SmartLink,
    AConfig.HasSmartLink, AConfig.SmartLink);
  ApplyOptTrackedBool(AOverlay.Build.HasStripSymbols, AOverlay.Build.StripSymbols,
    AConfig.HasStripSymbols, AConfig.StripSymbols);
  ApplyOptList(AOverlay.Build.HasLinkLibraries, AOverlay.Build.LinkLibraries, AConfig.LinkLibraries, False);
  ApplyOptArgList(AOverlay.Build.HasLinkerArgs, AOverlay.Build.LinkerArgs, AConfig.LinkerArgs);
  ApplyOptArgList(AOverlay.Build.HasFpcArgs, AOverlay.Build.FpcArgs, AConfig.FpcArgs);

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
  if SameText(EffProfile, 'debug') or SameText(EffProfile, 'release') then
    AResolvedProfileName := LowerCase(EffProfile)
  else
  begin
    AvailList := 'debug, release';
    for I := 0 to High(AManifest.Profiles) do
      if (not SameText(AManifest.Profiles[I].Name, 'debug')) and
         (not SameText(AManifest.Profiles[I].Name, 'release')) then
        AvailList := AvailList + ', ' + AManifest.Profiles[I].Name;
    RaiseManifestError(AManifest.ManifestPath, AManifest.RootLine,
      Format('Profile ''%s'' is not defined in ''%s.profiles'' (available: %s).',
        [EffProfile, ArtifactKindOf(AManifest.Kind).Name, AvailList]));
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
  Result.Mode := FpcModeInfo(fmObjFpc).Name;
  Result.LongStrings := True;
  Result.IncludePathsFromUnitPaths := True;
  Result.Subsystem := asConsole;
  Result.Pic := pmAuto;
  Result.Warnings.Notes := True;
  Result.Warnings.Hints := False;
  Result.Warnings.AsErrors := False;

  if SameText(EffProfile, 'debug') then
  begin
    AppendUniqueString(Result.Defines, 'DEBUG', True);
    Result.DebugInfo := FpcDebugInfoSpec(fdiDwarf2).Name;
    Result.HasAssertions := True;
    Result.Assertions := True;
    Result.HasExplicitChecks := True;
    AppendUniqueString(Result.Checks, FpcRuntimeCheckInfo(frcRange).Name, True);
    AppendUniqueString(Result.Checks, FpcRuntimeCheckInfo(frcOverflow).Name, True);
    AppendUniqueString(Result.Checks, FpcRuntimeCheckInfo(frcIo).Name, True);
  end
  else if SameText(EffProfile, 'release') then
  begin
    AppendUniqueString(Result.Defines, 'RELEASE', True);
    Result.DebugInfo := FpcDebugInfoSpec(fdiNone).Name;
    Result.HasAssertions := True;
    Result.Assertions := False;
    Result.HasOptimization := True;
    Result.Optimization := 2;
    Result.HasSmartLink := True;
    Result.SmartLink := True;
    Result.HasStripSymbols := True;
    Result.StripSymbols := True;
  end;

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
    Result.Heaptrc := True;
    Result.HasAssertions := True;
    Result.Assertions := True;
    if AManifest.HasTest then
    begin
      ApplyOptBool(AManifest.Test.Build.HasHeaptrc, AManifest.Test.Build.Heaptrc, Result.Heaptrc);
      ApplyOptBool(AManifest.Test.Build.HasAssertions, AManifest.Test.Build.Assertions, Result.Assertions);
    end;
  end;

  // 6. Expand includePathsFromUnitPaths (default true): unit paths first, then explicit include paths, deduplicated
  Result.HasExplicitIncludePaths := True;
  Result.ExplicitIncludePaths := Copy(Result.IncludePaths);
  if Result.IncludePathsFromUnitPaths then
  begin
    ExplicitIncludes := Result.IncludePaths;
    Result.IncludePaths := nil;
    MergeAdditiveList(Result.IncludePaths, Result.UnitPaths, PathsIgnoreCase);
    MergeAdditiveList(Result.IncludePaths, ExplicitIncludes, PathsIgnoreCase);
  end;

  // 7. Finalize names, entry & output validation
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
    RaiseManifestError(AManifest.ManifestPath, AManifest.RootLine,
      '''windows.manifest.file'' embeds a hand-written manifest and cannot be combined with other ''windows.manifest'' keys (check the targets and profile overlays).');

  if ARequireToolchain and ArtifactKindOf(Result.Kind).ProducesBinary and (Trim(Result.FpcSpec) = '') then
    RaiseManifestError(AManifest.ManifestPath, AManifest.RootLine,
      Format('Missing required ''%s.toolchain.fpc'' (e.g. ''3.2.2'' or ''3.3.1'').',
        [ArtifactKindOf(Result.Kind).Name]));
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
end;

end.
