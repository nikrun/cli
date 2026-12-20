unit nik.manifest.types;

interface

uses
  SysUtils, nik.types, nik.compiler.types;

type
  TManifestKind = (mkProgram, mkLibrary, mkPackage);
  TDependencySourceKind = (dskLocalPath, dskLocalArchive, dskGitRepo, dskArchiveUrl);

  { What a Git dependency pins: a SemVer range over the tags ('version'), a commit ('rev'), a branch, an
    exact tag, or a name that may be a branch or a tag (the compact form 'url@name'). }
  TGitPinKind = (gpkNone, gpkVersion, gpkCommit, gpkBranch, gpkTag, gpkRef);

  { The revision a Git dependency asks for. Value is the SemVer range, the lower-case commit prefix, the
    branch, the tag or the ref. }
  TGitPin = record
    Kind: TGitPinKind;
    Value: string;
    class function Make(PinKind: TGitPinKind; const PinValue: string): TGitPin; static;
    { The compact form 'Url@Value'; '' for an exact tag, which only the mapping form can name. }
    function Compact(const Url: string): string;
    { The key of the mapping form ('version', 'rev', 'branch', 'tag'); '' for a ref, which has none. }
    function FieldName: string;
    { As conflict messages show the requirement: '@<commit>', '@<branch> [branch]', 'tag:<tag>', '@<ref>'
      or the SemVer range. }
    function Describe: string;
  end;

  TDependencySpec = record
    Name: string;
    Kind: TDependencySourceKind;
    Path: string;
    Url: string;
    Pin: TGitPin;
    Subpath: string;
    Sha256: string;
    UnitPaths: TStringArray;
    IncludePaths: TStringArray;
    { Directories the patterns of UnitPaths and IncludePaths leave out, with everything below them. }
    ExcludePaths: TStringArray;
    HasIncludePathsFromUnitPaths: Boolean;
    IncludePathsFromUnitPaths: Boolean;
    DefinedLine: Integer;
  end;
  TDependencySpecArray = array of TDependencySpec;

  TToolchainOverlay = record
    HasFpcVersion: Boolean;
    FpcVersion: string;
    FpcVersionLine: Integer;
    HasTarget: Boolean;
    Target: string;
    TargetLine: Integer;
  end;

  TWarningsOverlay = record
    HasAsErrors: Boolean;
    AsErrors: Boolean;
    HasHints: Boolean;
    Hints: Boolean;
    HasNotes: Boolean;
    Notes: Boolean;
    HasSuppress: Boolean;
    Suppress: TStringArray;
  end;

  TBuildOverlay = record
    // Dialect & syntax
    HasMode: Boolean;
    Mode: string;
    HasLongStrings: Boolean;
    LongStrings: Boolean;
    HasCOperators: Boolean;
    COperators: Boolean;
    HasInline: Boolean;
    Inline: Boolean;
    HasModeSwitches: Boolean;
    ModeSwitches: TStringArray;

    // Subsystem & code generation
    HasSubsystem: Boolean;
    Subsystem: TCompileSubsystem;
    HasPic: Boolean;
    Pic: TCompilePicMode;
    HasCpuType: Boolean;
    CpuType: string;
    HasFpuType: Boolean;
    FpuType: string;
    HasStackSize: Boolean;
    StackSize: Integer;

    // Search paths & resources
    HasUnitPaths: Boolean;
    UnitPaths: TStringArray;
    HasIncludePaths: Boolean;
    IncludePaths: TStringArray;
    HasIncludePathsFromUnitPaths: Boolean;
    IncludePathsFromUnitPaths: Boolean;
    HasLibraryPaths: Boolean;
    LibraryPaths: TStringArray;
    HasObjectPaths: Boolean;
    ObjectPaths: TStringArray;
    HasResourcePaths: Boolean;
    ResourcePaths: TStringArray;
    HasExcludePaths: Boolean;
    ExcludePaths: TStringArray;

    // Conditional compilation
    HasDefines: Boolean;
    Defines: TStringArray;
    HasUndefines: Boolean;
    Undefines: TStringArray;

    // Debugging, assertions & runtime checks
    HasDebugInfo: Boolean;
    DebugInfo: string;
    HasHeaptrc: Boolean;
    Heaptrc: Boolean;
    HasAssertions: Boolean;
    Assertions: Boolean;
    HasChecks: Boolean;
    Checks: TStringArray;

    // Warnings & diagnostics
    Warnings: TWarningsOverlay;

    // Optimization & linking
    HasOptimization: Boolean;
    Optimization: Integer;
    HasSmartLink: Boolean;
    SmartLink: Boolean;
    HasStripSymbols: Boolean;
    StripSymbols: Boolean;
    HasLinkLibraries: Boolean;
    LinkLibraries: TStringArray;
    HasLinkerArgs: Boolean;
    LinkerArgs: TStringArray;

    // Escape hatch
    HasFpcArgs: Boolean;
    FpcArgs: TStringArray;
  end;

  // 'windows' section: VERSIONINFO strings, application manifest switches, icon and extra resources
  TWindowsInfoOverlay = record
    HasCompany: Boolean;
    Company: string;
    HasProduct: Boolean;
    Product: string;
    HasDescription: Boolean;
    Description: string;
    HasCopyright: Boolean;
    Copyright: string;
    HasComments: Boolean;
    Comments: string;
    HasInternalName: Boolean;
    InternalName: string;
    HasOriginalFilename: Boolean;
    OriginalFilename: string;
    HasFlags: Boolean;
    Flags: TStringArray;
  end;

  TWindowsManifestOverlay = record
    Present: Boolean;
    HasExecutionLevel: Boolean;
    ExecutionLevel: string;
    HasDpiAwareness: Boolean;
    DpiAwareness: string;
    HasLongPaths: Boolean;
    LongPaths: Boolean;
    HasUtf8: Boolean;
    Utf8: Boolean;
    HasSupportedOS: Boolean;
    SupportedOS: TStringArray;
    HasManifestFile: Boolean;
    ManifestFile: string;
  end;

  TWindowsOverlay = record
    Present: Boolean;
    HasIcon: Boolean;
    Icon: string;
    HasVersion: Boolean;
    Version: string;
    Info: TWindowsInfoOverlay;
    Manifest: TWindowsManifestOverlay;
    HasResources: Boolean;
    Resources: TStringArray;
  end;

  TManifestOverlay = record
    // Artifact metadata & entry/output
    HasName: Boolean;
    Name: string;
    HasVersion: Boolean;
    Version: string;
    HasDescription: Boolean;
    Description: string;
    HasLicense: Boolean;
    License: string;
    HasRepository: Boolean;
    Repository: string;
    HasAuthors: Boolean;
    Authors: TStringArray;
    HasEntry: Boolean;
    Entry: string;
    EntryLine: Integer;
    HasOutput: Boolean;
    Output: string;
    OutputLine: Integer;

    Toolchain: TToolchainOverlay;
    Build: TBuildOverlay;
    Windows: TWindowsOverlay;

    HasDependencies: Boolean;
    Dependencies: TDependencySpecArray;
  end;

  TNamedOverlay = record
    Name: string;
    Line: Integer;
    Overlay: TManifestOverlay;
  end;
  TNamedOverlayArray = array of TNamedOverlay;

  TParsedManifest = record
    ManifestPath: string;
    ProjectDir: string;
    SchemaVersion: Integer;
    Kind: TManifestKind;
    RootLine: Integer;

    Base: TManifestOverlay;
    HasTest: Boolean;
    TestLine: Integer;
    Test: TManifestOverlay;
    Targets: TNamedOverlayArray;
    Profiles: TNamedOverlayArray;
  end;

  TParsedTemplate = record
    TemplatePath: string;
    SchemaVersion: Integer;
    RootLine: Integer;
    Base: TManifestOverlay;
    Targets: TNamedOverlayArray;
    Profiles: TNamedOverlayArray;
  end;

  // Effective 'windows' section after all overlays; empty strings mean "not set" (defaults are
  // derived by the resource generator from the rest of the resolved manifest).
  TResolvedWindows = record
    Present: Boolean;
    Icon: string;
    Version: string;
    Company: string;
    Product: string;
    Description: string;
    Copyright: string;
    Comments: string;
    InternalName: string;
    OriginalFilename: string;
    Flags: TStringArray;
    HasManifest: Boolean;
    ExecutionLevel: string;
    DpiAwareness: string;
    HasLongPaths: Boolean;
    LongPaths: Boolean;
    HasUtf8: Boolean;
    Utf8: Boolean;
    SupportedOS: TStringArray;
    ManifestFile: string;
    Resources: TStringArray;
  end;

  TResolvedManifest = record
    ManifestPath: string;
    ProjectDir: string;
    Kind: TManifestKind;
    ForTest: Boolean;
    ProfileName: string;

    ProjectName: string;
    ProjectVersion: string;
    Description: string;
    License: string;
    Repository: string;
    Authors: TStringArray;
    Entry: string;
    HasExplicitOutput: Boolean;
    Output: string;

    FpcSpec: string;
    FpcSpecLine: Integer;
    TargetSpec: string;
    TargetSpecLine: Integer;

    UnitPaths: TStringArray;
    IncludePaths: TStringArray;
    HasExplicitIncludePaths: Boolean;
    ExplicitIncludePaths: TStringArray;
    IncludePathsFromUnitPaths: Boolean;
    LibraryPaths: TStringArray;
    ObjectPaths: TStringArray;
    ResourcePaths: TStringArray;
    { The merged excludePaths; the search-path lists above are already expanded and filtered with them. }
    ExcludePaths: TStringArray;
    { The UnitPaths entries a pattern produced, for the check on units that exist twice. }
    PatternUnitPaths: TStringArray;
    { Patterns that match no directory and exclusions that remove nothing, found while expanding. }
    PathPatternWarnings: TStringArray;
    { True when a search-path list has a pattern or excludePaths is set: the lists depend on the directories
      on disk. }
    HasPathPatterns: Boolean;
    LinkLibraries: TStringArray;

    { What the compiler gets of the settings; BuildCompileSpecFromManifest hands it on unchanged. }
    Build: TBuildSettings;

    Windows: TResolvedWindows;

    Dependencies: TDependencySpecArray;

    { Entry as an absolute path; '' when the manifest has no entry. }
    function AbsEntryPath: string;
    { The unit directories of the project as the compiler searches them: the directory of Entry first, then
      UnitPaths, absolute (relative ones against ProjectDir) and without duplicates. }
    function AbsUnitDirs: TStringArray;
    { IncludePaths, absolute and without duplicates. }
    function AbsIncludeDirs: TStringArray;
  end;

type
  { Numeric Windows file/product version (FILEVERSION major.minor.patch.build, each 0..65535). }
  TWindowsVersion = array[0..3] of Word;

{ Parses 'A.B.C' or 'A.B.C.D' where every part is a number from 0 to 65535. }
function TryParseWindowsVersion(const AText: string; out AVersion: TWindowsVersion): Boolean;

{ Derives the numeric version from a version string such as '1.4.2' (-> 1.4.2.0) or a CI tag such as
  'v0.2.0-build.16-channel.stable' (-> 0.2.0.16). Returns False (and 0.0.0.0) when no
  MAJOR.MINOR.PATCH prefix can be read or a part of it is over 65535, and False with the build number
  left out when that is over 65535. }
function TryDeriveWindowsVersion(const AVersionText: string; out AVersion: TWindowsVersion): Boolean;

const
  { The profiles every project has, before the ones of its nik.yaml. }
  BuiltInProfileNames: array[0..1] of string = ('debug', 'release');
  { A profile name becomes part of a cache directory name: only lowercase letters, digits and '-', so
    that names differing only in case cannot share a directory and '_' stays free to join profile and
    target. ProfileNamePattern says the same for the JSON schema. }
  ProfileNameChars = ['a'..'z', '0'..'9', '-'];
  ProfileNamePattern = '^[a-z0-9-]+$';

{ Whether Name (any case) is the name of a built-in profile. }
function IsBuiltInProfileName(const Name: string): Boolean;
{ The build settings a built-in profile starts from, before nik.yaml; False for any other name. }
function TryGetBuiltInProfile(const Name: string; out Build: TBuildOverlay): Boolean;

implementation

uses
  nik.paths, nik.fpc.catalog;

function IsBuiltInProfileName(const Name: string): Boolean;
var
  I: Integer;
begin
  for I := Low(BuiltInProfileNames) to High(BuiltInProfileNames) do
    if SameText(Name, BuiltInProfileNames[I]) then
      Exit(True);
  Result := False;
end;

function TryGetBuiltInProfile(const Name: string; out Build: TBuildOverlay): Boolean;
begin
  Build := Default(TBuildOverlay);
  Result := True;
  if SameText(Name, 'debug') then
  begin
    Build.HasDefines := True;
    Build.Defines := ['DEBUG'];
    Build.HasDebugInfo := True;
    Build.DebugInfo := FpcDebugInfoSpec(fdiDwarf2).Name;
    Build.HasAssertions := True;
    Build.Assertions := True;
    Build.HasChecks := True;
    Build.Checks := [FpcRuntimeCheckInfo(frcRange).Name, FpcRuntimeCheckInfo(frcOverflow).Name,
      FpcRuntimeCheckInfo(frcIo).Name];
  end
  else if SameText(Name, 'release') then
  begin
    Build.HasDefines := True;
    Build.Defines := ['RELEASE'];
    Build.HasDebugInfo := True;
    Build.DebugInfo := FpcDebugInfoSpec(fdiNone).Name;
    Build.HasAssertions := True;
    Build.Assertions := False;
    Build.HasOptimization := True;
    Build.Optimization := 2;
    Build.HasSmartLink := True;
    Build.SmartLink := True;
    Build.HasStripSymbols := True;
    Build.StripSymbols := True;
  end
  else
    Result := False;
end;

{ TGitPin }

class function TGitPin.Make(PinKind: TGitPinKind; const PinValue: string): TGitPin;
begin
  Result.Kind := PinKind;
  Result.Value := PinValue;
end;

function TGitPin.Compact(const Url: string): string;
begin
  if Kind in [gpkVersion, gpkCommit, gpkBranch, gpkRef] then
    Result := Url + '@' + Value
  else
    Result := '';
end;

function TGitPin.FieldName: string;
begin
  case Kind of
    gpkVersion: Result := 'version';
    gpkCommit: Result := 'rev';
    gpkBranch: Result := 'branch';
    gpkTag: Result := 'tag';
  else
    Result := '';
  end;
end;

function TGitPin.Describe: string;
begin
  case Kind of
    gpkCommit, gpkRef: Result := '@' + Value;
    gpkBranch: Result := '@' + Value + ' [branch]';
    gpkTag: Result := 'tag:' + Value;
  else
    Result := Value;
  end;
end;

{ TResolvedManifest }

function TResolvedManifest.AbsEntryPath: string;
begin
  if Trim(Entry) = '' then
    Exit('');
  Result := ResolveRelativePath(ProjectDir, Entry);
end;

function TResolvedManifest.AbsUnitDirs: TStringArray;
var
  I: Integer;
begin
  Result := nil;
  if Trim(Entry) <> '' then
    AppendUniqueDir(Result, ExtractFileDir(AbsEntryPath));
  for I := 0 to High(UnitPaths) do
    AppendUniqueDir(Result, ResolveRelativePath(ProjectDir, UnitPaths[I]));
end;

function TResolvedManifest.AbsIncludeDirs: TStringArray;
var
  I: Integer;
begin
  Result := nil;
  for I := 0 to High(IncludePaths) do
    AppendUniqueDir(Result, ResolveRelativePath(ProjectDir, IncludePaths[I]));
end;

function TryParseWindowsVersion(const AText: string; out AVersion: TWindowsVersion): Boolean;
var
  I, Part: Integer;
  Value: Int64;
  HasDigits, Failed: Boolean;
  Ch: Char;
begin
  for I := 0 to High(AVersion) do
    AVersion[I] := 0;
  Part := 0;
  Value := 0;
  HasDigits := False;
  Failed := False;
  // The end of the text acts as the final separator.
  for I := 1 to Length(AText) + 1 do
  begin
    if I <= Length(AText) then
      Ch := AText[I]
    else
      Ch := '.';
    if Ch = '.' then
    begin
      Failed := (not HasDigits) or (Part > High(AVersion));
      if Failed then
        Break;
      AVersion[Part] := Word(Value);
      Inc(Part);
      Value := 0;
      HasDigits := False;
    end
    else if (Ch >= '0') and (Ch <= '9') then
    begin
      Value := Value * 10 + (Ord(Ch) - Ord('0'));
      HasDigits := True;
      Failed := Value > High(Word);
      if Failed then
        Break;
    end
    else
    begin
      Failed := True;
      Break;
    end;
  end;
  Result := (not Failed) and ((Part = 3) or (Part = 4));
  if not Result then
    for I := 0 to High(AVersion) do
      AVersion[I] := 0;
end;

function TryDeriveWindowsVersion(const AVersionText: string; out AVersion: TWindowsVersion): Boolean;
const
  BUILD_MARKER = '-build.';
var
  Text, Core, Rest, Digits: string;
  I, P: Integer;
  BuildNumber: Int64;
begin
  Text := Trim(AVersionText);
  if (Text <> '') and ((Text[1] = 'v') or (Text[1] = 'V')) then
    Delete(Text, 1, 1);

  I := 1;
  while (I <= Length(Text)) and (Text[I] in ['0'..'9', '.']) do
    Inc(I);
  Core := Copy(Text, 1, I - 1);
  Rest := Copy(Text, I, MaxInt);

  Result := TryParseWindowsVersion(Core, AVersion);
  if not Result then
    Exit;

  // A three-part core takes the CI build number ('-build.N') as its fourth part.
  P := Pos(BUILD_MARKER, LowerCase(Rest));
  if (P = 1) and (Length(Core) - Length(StringReplace(Core, '.', '', [rfReplaceAll])) = 2) then
  begin
    Digits := '';
    I := P + Length(BUILD_MARKER);
    while (I <= Length(Rest)) and (Rest[I] in ['0'..'9']) do
    begin
      Digits := Digits + Rest[I];
      Inc(I);
    end;
    if (Digits <> '') and (Length(Digits) <= 5) then
    begin
      BuildNumber := StrToInt64(Digits);
      if BuildNumber <= High(Word) then
        AVersion[3] := Word(BuildNumber)
      else
        Result := False;
    end
    else if Digits <> '' then
      Result := False;
  end;
end;

end.
