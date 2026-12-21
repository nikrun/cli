unit nik.inspect.manifest;

{ What 'nik inspect manifest' reports about one nik.yaml or all below a directory, and the sections of the
  nik.yaml schema that 'nik help manifest' lists. }

interface

uses
  SysUtils, nik.platform, nik.manifest.schema;

type
  { What 'nik inspect manifest' reports. Empty strings stand for values that do not exist (JSON null). }
  TManifestFacts = record
    ManifestPath: string;
    ProjectDir: string;
    Kind: string;
    Name: string;
    Profiles: TStringArray;
    ActiveProfile: string;
    FpcVersion: string;
    Target: TPlatform;
    Host: TPlatform;
    EntryPath: string;
    SdkInstalled: Boolean;
    SdkId: string;
  end;

  { One entry of 'nik inspect manifest --recursive'. }
  TManifestEntry = record
    Success: Boolean;
    ManifestPath: string;
    ProjectDir: string;
    ErrorMessage: string;
    ProfileUndefined: Boolean;
    Facts: TManifestFacts;
  end;
  TManifestEntryArray = array of TManifestEntry;

  TRecursiveManifestResult = record
    RootDir: string;
    Manifests: TManifestEntryArray;
  end;

  TSchemaSectionEntry = record
    Name: string;
    Description: string;
    FieldPrefix: string;
    UseScope: Boolean;
    Scope: TManifestScope;
    CheckPackageAllowed: Boolean;
  end;
  TSchemaSectionEntryArray = array of TSchemaSectionEntry;

{ The facts of the nik.yaml of ManifestOverride (the nearest one when empty) resolved with ProfileName. }
function QueryManifestFacts(const ManifestOverride, ProfileName: string): TManifestFacts;
{ The nik.yaml files in RootDir (the current directory when empty) and below it, a directory in front of the
  ones in it and those ordered by name. Links, .nik, .git and node_modules are left out. }
function FindManifestFilesRecursive(const RootDir: string): TStringArray;
{ The facts of all these files. One without the profile ProfileName is resolved with the default profile. }
function QueryManifestFactsRecursive(const RootDir, ProfileName: string): TRecursiveManifestResult;
{ The section named SectionFilter, or all sections when it is empty; raises ENikError for an unknown name. }
function SelectSchemaSections(const SectionFilter: string): TSchemaSectionEntryArray;
function KeysForSchemaSection(const Section: TSchemaSectionEntry): TManifestKeySpecArray;

implementation

uses
  Types,
  nik.types, nik.host, nik.paths, nik.sort, nik.sdk.component.compiler, nik.sdk.resolve, nik.cross,
  nik.manifest.types, nik.manifest.kind, nik.manifest.io, nik.manifest.resolve, nik.project;

{ The built-in profiles, then those of Manifest, each once. }
function ListProfiles(const Manifest: TParsedManifest): TStringArray;
var
  I: Integer;
begin
  Result := nil;
  for I := 0 to High(BuiltInProfileNames) do
    AppendString(Result, BuiltInProfileNames[I]);
  for I := 0 to High(Manifest.Profiles) do
    AppendUniqueString(Result, Manifest.Profiles[I].Name, True);
end;

function QueryManifestFacts(const ManifestOverride, ProfileName: string): TManifestFacts;
var
  Parsed: TParsedManifest;
  Resolved: TResolvedManifest;
  Target: TPlatform;
  Sdk: TInstalledCompiler;
begin
  Result := Default(TManifestFacts);
  Parsed := LoadManifestFile(FindManifestFile(ManifestOverride));
  Result.Host := GetHostPlatform;

  Target := ResolvePlatformTriplet(ResolveEffectiveTargetSpec(Parsed, ProfileName, False));
  Resolved := ResolveManifestConfig(Parsed, ProfileName, Target, False, False, False);

  Result.FpcVersion := Trim(Resolved.FpcSpec);
  if (Result.FpcVersion <> '') and
     TryFindInstalledProjectSdk(Result.FpcVersion, Resolved.TargetSpec, Sdk) then
  begin
    Result.SdkInstalled := True;
    Result.SdkId := Sdk.Manifest.Id;
  end;
  Result.Target := ResolvePlatformTriplet(Resolved.TargetSpec);
  Resolved := ResolveManifestConfig(Parsed, ProfileName, Result.Target, False, False, False);

  Result.ManifestPath := Resolved.ManifestPath;
  Result.ProjectDir := Resolved.ProjectDir;
  Result.Kind := ArtifactKindOf(Resolved.Kind).Name;
  Result.Name := Resolved.ProjectName;
  Result.Profiles := ListProfiles(Parsed);
  Result.ActiveProfile := Resolved.ProfileName;
  if Trim(Resolved.Entry) <> '' then
    Result.EntryPath := ResolveRelativePath(Resolved.ProjectDir, Resolved.Entry);
end;

function IsIgnoredManifestDir(const Name: string): Boolean;
begin
  Result := SameText(Name, '.nik') or SameText(Name, '.git') or SameText(Name, 'node_modules');
end;

function CompareNamesAt(Names: Pointer; Left, Right: Integer): Integer;
begin
  Result := CompareText(TStringArray(Names)[Left], TStringArray(Names)[Right]);
end;

{$push}{$warn SYMBOL_PLATFORM off}
{ The names of the directories in Dir to search for manifests, without links. }
function ManifestSubdirectories(const Dir: string): TStringArray;
var
  Rec: TSearchRec;
begin
  Result := nil;
  if FindFirst(JoinPath(Dir, AllFilesMask), faAnyFile or faSymLink, Rec) <> 0 then
    Exit;
  try
    repeat
      if ((Rec.Attr and faDirectory) <> 0) and ((Rec.Attr and faSymLink) = 0) and (Rec.Name <> '.') and
         (Rec.Name <> '..') and (not IsIgnoredManifestDir(Rec.Name)) then
        AppendString(Result, Rec.Name);
    until FindNext(Rec) <> 0;
  finally
    FindClose(Rec);
  end;
end;
{$pop}

procedure CollectManifestFiles(const Dir: string; var Files: TStringArray);
var
  Manifest: string;
  Names: TStringArray;
  Order: TIntegerDynArray;
  I: Integer;
begin
  Manifest := ManifestInDir(Dir);
  if Manifest <> '' then
    AppendString(Files, ExpandFileName(Manifest));
  Names := ManifestSubdirectories(Dir);
  Order := IdentityIndices(Length(Names));
  StableSortIndices(Order, @CompareNamesAt, Pointer(Names));
  for I := 0 to High(Order) do
    CollectManifestFiles(JoinPath(Dir, Names[Order[I]]), Files);
end;

{ RootDir as an absolute path without a separator at the end, the current directory when it is empty. }
function AbsoluteRootDir(const RootDir: string): string;
begin
  if Trim(RootDir) = '' then
    Result := GetCurrentDir
  else
    Result := ExpandFileName(NormalizeNativeSeparators(RootDir));
  Result := ExcludeTrailingPathDelimiter(Result);
end;

function FindManifestFilesRecursive(const RootDir: string): TStringArray;
var
  AbsRoot: string;
begin
  Result := nil;
  AbsRoot := AbsoluteRootDir(RootDir);
  if not DirectoryExists(AbsRoot) then
    raise ENikError.CreateFmt('Directory not found: `%s`', [RootDir]);
  CollectManifestFiles(AbsRoot, Result);
end;

function ProfileListContains(const Profiles: TStringArray; const Target: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(Profiles) do
    if SameText(Profiles[I], Target) then
      Exit(True);
  Result := False;
end;

function TryQueryManifestFacts(const ManifestPath, ProfileName: string;
  out Facts: TManifestFacts; out ErrMsg: string): Boolean;
begin
  Facts := Default(TManifestFacts);
  ErrMsg := '';
  try
    Facts := QueryManifestFacts(ManifestPath, ProfileName);
    Result := True;
  except
    on E: ENikError do
    begin
      ErrMsg := E.Message;
      Result := False;
    end;
  end;
end;

{ The facts of ManifestPath, or why it has none. }
function QueryManifestEntry(const ManifestPath, ProfileName: string): TManifestEntry;
var
  Fallback: TManifestFacts;
  FallbackError: string;
begin
  Result := Default(TManifestEntry);
  Result.ManifestPath := ManifestPath;
  Result.ProjectDir := ExtractFileDir(ManifestPath);
  Result.Success := TryQueryManifestFacts(ManifestPath, ProfileName, Result.Facts, Result.ErrorMessage);
  if (not Result.Success) and (not SameText(ProfileName, DefaultProfileName)) and
     TryQueryManifestFacts(ManifestPath, DefaultProfileName, Fallback, FallbackError) and
     (not ProfileListContains(Fallback.Profiles, ProfileName)) then
  begin
    Result.Success := True;
    Result.ProfileUndefined := True;
    Result.Facts := Fallback;
  end;
  if Result.Success then
  begin
    Result.ManifestPath := Result.Facts.ManifestPath;
    Result.ProjectDir := Result.Facts.ProjectDir;
  end;
end;

function QueryManifestFactsRecursive(const RootDir, ProfileName: string): TRecursiveManifestResult;
var
  Paths: TStringArray;
  I: Integer;
begin
  Result := Default(TRecursiveManifestResult);
  Result.RootDir := AbsoluteRootDir(RootDir);
  Paths := FindManifestFilesRecursive(Result.RootDir);
  SetLength(Result.Manifests, Length(Paths));
  for I := 0 to High(Paths) do
    Result.Manifests[I] := QueryManifestEntry(Paths[I], ProfileName);
end;

function SchemaSections: TSchemaSectionEntryArray;

  procedure AddSection(const Name, Description, FieldPrefix: string; UseScope: Boolean;
    Scope: TManifestScope; CheckPackageAllowed: Boolean);
  var
    N: Integer;
  begin
    N := Length(Result);
    SetLength(Result, N + 1);
    Result[N].Name := Name;
    Result[N].Description := Description;
    Result[N].FieldPrefix := FieldPrefix;
    Result[N].UseScope := UseScope;
    Result[N].Scope := Scope;
    Result[N].CheckPackageAllowed := CheckPackageAllowed;
  end;

begin
  Result := nil;
  AddSection('root', 'Top-level keys of nik.yaml (choose one of program, library, or package)',
    'root', True, msDocRoot, False);
  AddSection('artifact', 'Metadata and sections below program, library, or package',
    'artifact', True, msArtifact, True);
  AddSection('toolchain', 'Free Pascal SDK version and target triplet selection',
    'toolchain', True, msToolchain, False);
  AddSection('build', 'Compiler dialect, search paths, defines, checks, warnings and optimization',
    'build', True, msBuild, False);
  AddSection('warnings', 'Compiler warning, hint, note and message suppression settings (build.warnings)',
    'warnings', True, msWarnings, False);
  AddSection('dependencies', 'Mapping keys below dependencies.<alias> (paths, URLs, constraints)',
    'dependencies', True, msDependency, False);
  AddSection('test', 'Test build overlay (test.*); tests are auto-discovered',
    'test', True, msTest, False);
  AddSection('targets', 'Platform selectors below targets.<selector>',
    'targets', True, msTargets, False);
  AddSection('profiles', 'Built-in profiles below profiles.<name> (custom names are also allowed)',
    'profiles', False, msDocRoot, False);
  AddSection('overlay', 'Keys allowed inside targets.<selector> and profiles.<name>',
    'overlay', True, msSubOverlay, True);
  AddSection('windows', 'Windows icon, version properties and application manifest (windows.*)',
    'windows', True, msWindows, False);
  AddSection('windows.info', 'Windows VERSIONINFO string properties (windows.info.*)',
    'windows.info', True, msWindowsInfo, False);
  AddSection('windows.manifest', 'Embedded Windows application manifest settings (windows.manifest.*)',
    'windows.manifest', True, msWindowsManifest, False);
end;

function SelectSchemaSections(const SectionFilter: string): TSchemaSectionEntryArray;
var
  All: TSchemaSectionEntryArray;
  Names: TStringArray;
  Wanted: string;
  I: Integer;
begin
  All := SchemaSections;
  Wanted := Trim(SectionFilter);
  if Wanted = '' then
    Exit(All);

  Names := nil;
  for I := 0 to High(All) do
  begin
    if SameText(All[I].Name, Wanted) then
      Exit(Copy(All, I, 1));
    AppendString(Names, All[I].Name);
  end;
  raise ENikError.CreateFmt('Unknown schema section `%s` (available: %s).', [Wanted, JoinCommaSeparated(Names)]);
end;

function KeysForSchemaSection(const Section: TSchemaSectionEntry): TManifestKeySpecArray;
begin
  if Section.UseScope then
    Result := ManifestScopeKeySpecs(Section.Scope)
  else
    Result := ManifestBuiltInProfileSpecs;
end;

end.
