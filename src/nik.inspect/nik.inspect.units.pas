unit nik.inspect.units;

{ The project whose code 'nik inspect' reads (manifest, SDK, unit directories) and the files of its units: one
  unit by name, or the files that may declare a symbol. The code tools must be set up for the project
  (TNikSymbolIndex.ConfigureWorkspace) before units of the SDK are looked up. }

interface

uses
  SysUtils, Contnrs, nik.sdk.component.compiler, nik.lsp.workspace;

type
  { A Pascal file and where it comes from. }
  TUnitFile = record
    FilePath: string;
    Origin: string;      { 'project', 'dependency', 'sdk-rtl', 'sdk-packages' }
    PackageName: string; { non-empty when Origin = 'dependency' }
  end;

  { What the inspection knows about the project of a nik.yaml, or of the current directory without one. }
  TInspectWorkspace = record
  private
    procedure UseSdk(const Sdk: TInstalledCompiler);
    function TryFindSdkUnit(const UnitName: string; out UnitFile: TUnitFile): Boolean;
    function FindSdkSourceFile(const UnitName: string; out Origin: string): string;
    { The directories of the RTL source for the target, the most specific first: those of its system and its
      processor, then objpas. }
    function RtlDirs: TStringArray;
    { The source directories of the packages for the target. With OnlyInstalled only those of packages that have
      compiled units for the target, if the SDK has compiled units at all. }
    function PackageDirs(OnlyInstalled: Boolean): TStringArray;
  public
    ManifestPath: string;       { '' without nik.yaml }
    Profile: string;            { '' without nik.yaml }
    BaseDir: string;
    SdkInstallPath: string;     { '' without an installed SDK }
    SdkFpcVersion: string;
    SdkPaths: TCompilerResolvedPaths;
    TargetOs: string;
    TargetCpuArch: string;
    IsReady: Boolean;
    Context: TNikWorkspaceContext;
    ProjectUnitDirs: TStringArray;
    { The project of ManifestOverride, or of the nearest nik.yaml above the current directory. }
    class function Open(const ManifestOverride, ProfileName: string; UseTestContext: Boolean): TInspectWorkspace;
      static;
    { Looks for the unit in the project, then its dependencies, then the SDK. }
    function TryFindUnit(const UnitName: string; out UnitFile: TUnitFile): Boolean;
    { TryFindUnit, but raises ENikError when there is no such unit. }
    function FindUnit(const UnitName: string): TUnitFile;
  end;

  { The files a symbol search has to read, each once and in the order they were added. }
  TSymbolFiles = class
  private type
    TEntry = record
      UnitFile: TUnitFile;
      IsMatch: Boolean;  { known to contain the names, here or in an include file }
    end;
  private
    FWorkspace: TInspectWorkspace;
    FMemberLower: string;
    FContainerLower: string;
    FAllSections: Boolean;
    FEntries: array of TEntry;
    FSeen: TFPHashList;
    procedure Add(const FilePath, Origin, PackageName: string; IsMatch: Boolean);
    procedure AddDirectory(const Dir, Origin, PackageName: string);
    procedure AddRtl;
    { Adds those of the RTL units UnitNames that exist when an include file in IncludeDir contains the names. }
    procedure AddUnitsOfIncludes(const IncludeDir: string; const UnitNames: array of string;
      const Dirs: TStringArray);
    function FindRtlUnit(const Name: string; const Dirs: TStringArray): string;
    function FileContainsNames(const FilePath: string; WholeFile: Boolean): Boolean;
    function GetFile(Index: Integer): TUnitFile;
  public
    { For the search for the symbol MemberName, with ContainerName <> '' of a type with that name. Without
      AllSections only the text before the implementation section counts. }
    constructor Create(const Workspace: TInspectWorkspace; const MemberName, ContainerName: string;
      AllSections: Boolean);
    destructor Destroy; override;
    procedure AddProject;
    procedure AddDependencies;
    procedure AddSdk;
    function Count: Integer;
    { False when the text of the file shows that it cannot declare the symbol. }
    function MayDeclare(Index: Integer): Boolean;
    property Files[Index: Integer]: TUnitFile read GetFile; default;
  end;

{ The nik.yaml of ManifestOverride, or the nearest one from StartDir upwards; '' when there is none. }
function FindInspectManifest(const ManifestOverride, StartDir: string): string;
{ ProfileName, or the default profile when it is empty. }
function InspectProfile(const ProfileName: string): string;
{ Resolves the project of ManifestPath, without an installed compiler from the manifest alone. Raises
  ENikError for an invalid manifest or an unknown profile. }
function ResolveInspectContext(const ManifestPath, ProfileName: string; ForTest: Boolean;
  out Context: TNikWorkspaceContext): Boolean;
{ Raises ENikError when Name is a path instead of the name of a unit. }
procedure CheckIsUnitName(const Name: string);
{ The path of the unit UnitName (.pas, .pp, .p, without case) in Dir as it is written on disk, '' when there
  is none. }
function FindUnitFileInDir(const Dir, UnitName: string): string;

implementation

uses
  CodeToolManager,
  nik.types, nik.platform, nik.host, nik.paths, nik.paths.patterns, nik.fs, nik.sdk, nik.sdk.resolve,
  nik.manifest.types, nik.manifest.kind, nik.manifest.io, nik.pkg.types, nik.project;

const
  UnitExtensions: array[0..2] of string = ('.pas', '.pp', '.p');
  OriginProject = 'project';
  OriginDependency = 'dependency';
  OriginRtl = 'sdk-rtl';
  OriginPackages = 'sdk-packages';

function FindInspectManifest(const ManifestOverride, StartDir: string): string;
begin
  if Trim(ManifestOverride) <> '' then
    Result := FindManifestFile(ManifestOverride)
  else
    Result := FindManifestUpwards(StartDir);
end;

function InspectProfile(const ProfileName: string): string;
begin
  Result := Trim(ProfileName);
  if Result = '' then
    Result := DefaultProfileName;
end;

function ResolveInspectContext(const ManifestPath, ProfileName: string; ForTest: Boolean;
  out Context: TNikWorkspaceContext): Boolean;
var
  Warning: string;
begin
  if ForTest then
    Result := ResolveLspTestWorkspace(ExtractFileDir(ManifestPath), ManifestPath, ProfileName, Context, Warning)
  else
    Result := ResolveLspWorkspace(ExtractFileDir(ManifestPath), ManifestPath, ProfileName, Context, Warning);
  if not Result then
    Result := ResolveLspWorkspaceWithoutCompiler(ManifestPath, ProfileName, ForTest, Context);
end;

procedure CheckIsUnitName(const Name: string);
begin
  if (Pos('/', Name) > 0) or (Pos('\', Name) > 0) or (Pos('..', Name) > 0) then
    raise ENikError.CreateFmt(
      'Expected a unit name, not a file path: `%s` (use `nik inspect outline <file>` for files).', [Name]);
end;

function FindUnitFileInDir(const Dir, UnitName: string): string;
var
  CleanDir, Ext: string;
  {$IFDEF WINDOWS}
  Found: TStringArray;
  {$ELSE}
  Candidate: string;
  Names: TStringArray;
  {$ENDIF}
begin
  Result := '';
  CleanDir := ExpandFileName(NormalizeNativeSeparators(Dir));

  {$IFDEF WINDOWS}
  for Ext in UnitExtensions do
  begin
    Found := ListFiles(CleanDir, UnitName + Ext);
    if Length(Found) > 0 then
      Exit(JoinPath(CleanDir, Found[0]));
  end;
  {$ELSE}
  {$IFNDEF DARWIN}
  // On case-sensitive Unix filesystems, FileExists only succeeds on exact on-disk casing.
  // On macOS (typically case-insensitive APFS), scan the directory so CodeTools receives
  // the exact on-disk filename casing.
  for Ext in UnitExtensions do
  begin
    Candidate := JoinPath(CleanDir, UnitName + Ext);
    if FileExists(Candidate) then
      Exit(Candidate);
    Candidate := JoinPath(CleanDir, LowerCase(UnitName) + Ext);
    if FileExists(Candidate) then
      Exit(Candidate);
  end;
  {$ENDIF}
  Names := ListFiles(CleanDir, AllFilesMask);
  for Ext in UnitExtensions do
    for Candidate in Names do
      if SameText(Candidate, UnitName + Ext) then
        Exit(JoinPath(CleanDir, Candidate));
  {$ENDIF}
end;

{ FindUnitFileInDir for Dir and the directories up to MaxDepth levels below it. }
function FindUnitFileBelow(const Dir, UnitName: string; MaxDepth: Integer): string;
var
  Name: string;
begin
  Result := FindUnitFileInDir(Dir, UnitName);
  if (Result <> '') or (MaxDepth <= 0) then
    Exit;
  for Name in ListSubdirectories(Dir) do
  begin
    Result := FindUnitFileBelow(JoinPath(Dir, Name), UnitName, MaxDepth - 1);
    if Result <> '' then
      Exit;
  end;
end;

function FindUnitFileInDirs(const Dirs: TStringArray; const UnitName: string): string;
var
  Dir: string;
begin
  for Dir in Dirs do
  begin
    Result := FindUnitFileInDir(Dir, UnitName);
    if Result <> '' then
      Exit;
  end;
  Result := '';
end;

{ The unit as the code tools find it in the unit sets of the SDK, '' when it is not on disk. }
function UnitSetFile(const BaseDir, UnitName: string): string;
begin
  Result := Trim(CodeToolBoss.FindUnitInUnitSet(BaseDir, UnitName));
  if not FileExists(Result) then
    Result := '';
end;

{ The name Free Pascal's sources use for the group of systems Os belongs to, '' for one of its own. }
function SystemFamily(const Os: string): string;
begin
  if (Os = 'win32') or (Os = OsName(osWin64)) then
    Result := 'win'
  else if (Os = OsName(osLinux)) or (Os = OsName(osDarwin)) or (Os = 'freebsd') or (Os = 'openbsd') or
          (Os = 'netbsd') then
    Result := 'unix'
  else
    Result := '';
end;

{ The name of the package FilePath belongs to: the one with the longest directory above it. }
function OwningPackageName(const FilePath: string; const Packages: TResolvedPackageArray): string;
var
  I, BestLen: Integer;
begin
  Result := '';
  BestLen := 0;
  for I := 0 to High(Packages) do
    if (Length(Packages[I].RootDir) > BestLen) and IsPathInside(FilePath, Packages[I].RootDir) then
    begin
      BestLen := Length(Packages[I].RootDir);
      Result := Packages[I].Name;
    end;
end;

{ The newest installed SDK for this machine, or the last one installed for another. }
function TrySelectStandaloneSdk(out Sdk: TInstalledCompiler): Boolean;
var
  Sdks: TInstalledCompilerArray;
  I: Integer;
begin
  Sdk := Default(TInstalledCompiler);
  try
    Sdks := ListInstalledCompilers;
  except
    Exit(False);
  end;
  Result := Length(Sdks) > 0;
  if not Result then
    Exit;
  for I := High(Sdks) downto 0 do
    if Sdks[I].Manifest.HostPlatform = GetHostPlatform then
    begin
      Sdk := Sdks[I];
      Exit;
    end;
  Sdk := Sdks[High(Sdks)];
end;

{ TInspectWorkspace }

class function TInspectWorkspace.Open(const ManifestOverride, ProfileName: string;
  UseTestContext: Boolean): TInspectWorkspace;
var
  ForTest: Boolean;
  Sdk: TInstalledCompiler;
  Dir: string;
begin
  Result := Default(TInspectWorkspace);
  Result.TargetOs := GetHostPlatform.OsName;
  Result.TargetCpuArch := GetHostPlatform.CpuArchName;

  Result.ManifestPath := FindInspectManifest(ManifestOverride, GetCurrentDir);
  if Result.ManifestPath = '' then
  begin
    Result.BaseDir := GetCurrentDir;
    AppendUniqueDir(Result.ProjectUnitDirs, Result.BaseDir);
    if TrySelectStandaloneSdk(Sdk) then
      Result.UseSdk(Sdk);
    Exit;
  end;

  Result.Profile := InspectProfile(ProfileName);
  ForTest := ResolvesForTests(LoadManifestFile(Result.ManifestPath), UseTestContext);
  Result.IsReady := ResolveInspectContext(Result.ManifestPath, Result.Profile, ForTest, Result.Context);
  if Result.Context.HostSdk.InstallPath <> '' then
  begin
    Result.UseSdk(Result.Context.HostSdk);
    if Result.Context.Target.Os <> osUnknown then
      Result.TargetOs := Result.Context.Target.OsName;
    if Result.Context.Target.CpuArch <> caUnknown then
      Result.TargetCpuArch := Result.Context.Target.CpuArchName;
  end;
  Result.BaseDir := Result.Context.ProjectDir;
  Result.ProjectUnitDirs := Copy(Result.Context.UnitDirs);
  if ForTest then
    for Dir in Result.Context.TestRoots do
      AppendUniqueDir(Result.ProjectUnitDirs, Dir);
end;

procedure TInspectWorkspace.UseSdk(const Sdk: TInstalledCompiler);
begin
  SdkInstallPath := Sdk.InstallPath;
  SdkFpcVersion := Sdk.Manifest.FpcVersion;
  SdkPaths := Sdk.ResolvePaths;
  if Sdk.Manifest.HostOs <> '' then
    TargetOs := LowerCase(Trim(Sdk.Manifest.HostOs));
  if Sdk.Manifest.HostCpuArch <> '' then
    TargetCpuArch := LowerCase(Trim(Sdk.Manifest.HostCpuArch));
end;

function TInspectWorkspace.RtlDirs: TStringArray;
var
  Root, Family: string;
begin
  Result := nil;
  Root := SdkPaths.RtlSourceDir;
  if TargetOs <> '' then
    AppendUniqueDir(Result, JoinPath(Root, TargetOs));
  Family := SystemFamily(TargetOs);
  if Family <> '' then
    AppendUniqueDir(Result, JoinPath(Root, Family));
  if Family = 'unix' then
    AppendUniqueDir(Result, JoinPath(Root, 'bsd'));
  if TargetCpuArch <> '' then
    AppendUniqueDir(Result, JoinPath(Root, TargetCpuArch));
  AppendUniqueDir(Result, JoinPath(Root, 'objpas'));
end;

function TInspectWorkspace.PackageDirs(OnlyInstalled: Boolean): TStringArray;
var
  Name, PackageDir, SourceDir, Family: string;
begin
  Result := nil;
  OnlyInstalled := OnlyInstalled and (SdkPaths.UnitsDir <> '') and DirectoryExists(SdkPaths.UnitsDir);
  Family := SystemFamily(TargetOs);
  for Name in ListSubdirectories(SdkPaths.PackagesSourceDir) do
  begin
    if OnlyInstalled and (not DirectoryExists(JoinPath(SdkPaths.UnitsDir, Name))) then
      Continue;
    PackageDir := JoinPath(SdkPaths.PackagesSourceDir, Name);
    SourceDir := JoinPath(PackageDir, 'src');
    AppendUniqueDir(Result, SourceDir);
    if TargetOs <> '' then
      AppendUniqueDir(Result, JoinPath(SourceDir, TargetOs));
    if Family <> '' then
      AppendUniqueDir(Result, JoinPath(SourceDir, Family));
    AppendUniqueDir(Result, PackageDir);
  end;
end;

function TInspectWorkspace.FindSdkSourceFile(const UnitName: string; out Origin: string): string;
var
  Dirs: TStringArray;
  ObjPasDir: string;
begin
  Result := '';
  Origin := OriginRtl;
  if (SdkPaths.RtlSourceDir <> '') and DirectoryExists(SdkPaths.RtlSourceDir) then
  begin
    ObjPasDir := JoinPath(SdkPaths.RtlSourceDir, 'objpas');
    Dirs := RtlDirs;
    AppendUniqueDir(Dirs, JoinPath(ObjPasDir, 'sysutils'));
    AppendUniqueDir(Dirs, JoinPath(ObjPasDir, 'classes'));
    AppendUniqueDir(Dirs, JoinPath(SdkPaths.RtlSourceDir, 'inc'));
    Result := FindUnitFileInDirs(Dirs, UnitName);
    if Result = '' then
      Result := FindUnitFileBelow(SdkPaths.RtlSourceDir, UnitName, 3);
    if Result <> '' then
      Exit;
  end;

  Origin := OriginPackages;
  if (SdkPaths.PackagesSourceDir <> '') and DirectoryExists(SdkPaths.PackagesSourceDir) then
  begin
    Result := FindUnitFileInDirs(PackageDirs(False), UnitName);
    if Result = '' then
      Result := FindUnitFileBelow(SdkPaths.PackagesSourceDir, UnitName, 4);
  end;
end;

function TInspectWorkspace.TryFindSdkUnit(const UnitName: string; out UnitFile: TUnitFile): Boolean;
begin
  UnitFile := Default(TUnitFile);
  if SdkInstallPath = '' then
    Exit(False);

  UnitFile.FilePath := UnitSetFile(BaseDir, UnitName);
  if UnitFile.FilePath = '' then
  begin
    UnitFile.FilePath := Trim(CodeToolBoss.FindUnitInUnitLinks(BaseDir, UnitName));
    if not FileExists(UnitFile.FilePath) then
      UnitFile.FilePath := '';
  end;
  if (UnitFile.FilePath <> '') and IsPathInside(UnitFile.FilePath, SdkInstallPath) then
  begin
    if (SdkPaths.PackagesSourceDir <> '') and IsPathInside(UnitFile.FilePath, SdkPaths.PackagesSourceDir) then
      UnitFile.Origin := OriginPackages
    else
      UnitFile.Origin := OriginRtl;
  end
  else
    UnitFile.FilePath := FindSdkSourceFile(UnitName, UnitFile.Origin);
  Result := UnitFile.FilePath <> '';
end;

function TInspectWorkspace.TryFindUnit(const UnitName: string; out UnitFile: TUnitFile): Boolean;
begin
  UnitFile := Default(TUnitFile);
  UnitFile.Origin := OriginProject;
  UnitFile.FilePath := FindUnitFileInDirs(ProjectUnitDirs, UnitName);
  if UnitFile.FilePath = '' then
  begin
    UnitFile.Origin := OriginDependency;
    UnitFile.FilePath := FindUnitFileInDirs(Context.Packages.UnitPaths, UnitName);
    if UnitFile.FilePath <> '' then
      UnitFile.PackageName := OwningPackageName(UnitFile.FilePath, Context.Packages.Packages);
  end;
  Result := (UnitFile.FilePath <> '') or TryFindSdkUnit(UnitName, UnitFile);
  if Result then
    UnitFile.FilePath := ExpandFileName(NormalizeNativeSeparators(UnitFile.FilePath));
end;

function TInspectWorkspace.FindUnit(const UnitName: string): TUnitFile;
begin
  if TryFindUnit(UnitName, Result) then
    Exit;
  if SdkInstallPath = '' then
    raise ENikError.CreateFmt('Unit not found: `%s` (checked project/dependency search paths; no matching ' +
      'Free Pascal SDK is installed).', [UnitName]);
  raise ENikError.CreateFmt('Unit not found: `%s` (checked project, dependency and SDK unit sources in `%s`).',
    [UnitName, SdkInstallPath]);
end;

{ TSymbolFiles }

constructor TSymbolFiles.Create(const Workspace: TInspectWorkspace; const MemberName, ContainerName: string;
  AllSections: Boolean);
begin
  inherited Create;
  FWorkspace := Workspace;
  FMemberLower := LowerCase(MemberName);
  FContainerLower := LowerCase(ContainerName);
  FAllSections := AllSections;
  FSeen := TFPHashList.Create;
end;

destructor TSymbolFiles.Destroy;
begin
  FSeen.Free;
  inherited Destroy;
end;

function TSymbolFiles.Count: Integer;
begin
  Result := Length(FEntries);
end;

function TSymbolFiles.GetFile(Index: Integer): TUnitFile;
begin
  Result := FEntries[Index].UnitFile;
end;

procedure TSymbolFiles.Add(const FilePath, Origin, PackageName: string; IsMatch: Boolean);
var
  FullPath: string;
  Index: Integer;
begin
  FullPath := ExpandFileName(NormalizeNativeSeparators(FilePath));
  // The hash holds the index + 1, 0 is no entry
  Index := Integer(PtrUInt(FSeen.Find(LowerCase(FullPath)))) - 1;
  if Index >= 0 then
  begin
    if IsMatch then
      FEntries[Index].IsMatch := True;
    Exit;
  end;
  Index := Length(FEntries);
  SetLength(FEntries, Index + 1);
  FEntries[Index].UnitFile.FilePath := FullPath;
  FEntries[Index].UnitFile.Origin := Origin;
  FEntries[Index].UnitFile.PackageName := PackageName;
  FEntries[Index].IsMatch := IsMatch;
  FSeen.Add(LowerCase(FullPath), Pointer(PtrUInt(Index + 1)));
end;

procedure TSymbolFiles.AddDirectory(const Dir, Origin, PackageName: string);
var
  Name: string;
begin
  for Name in ListFiles(NormalizeNativeSeparators(Dir), AllFilesMask) do
    if IsUnitFileName(Name) then
      Add(JoinPath(Dir, Name), Origin, PackageName, False);
end;

procedure TSymbolFiles.AddProject;
var
  Dir: string;
begin
  for Dir in FWorkspace.ProjectUnitDirs do
    AddDirectory(Dir, OriginProject, '');
end;

procedure TSymbolFiles.AddDependencies;
var
  Dir: string;
begin
  for Dir in FWorkspace.Context.Packages.UnitPaths do
    AddDirectory(Dir, OriginDependency, OwningPackageName(Dir, FWorkspace.Context.Packages.Packages));
end;

procedure TSymbolFiles.AddSdk;
var
  Dir: string;
begin
  if (FWorkspace.SdkInstallPath = '') or (not DirectoryExists(FWorkspace.SdkInstallPath)) then
    Exit;
  if (FWorkspace.SdkPaths.RtlSourceDir <> '') and DirectoryExists(FWorkspace.SdkPaths.RtlSourceDir) then
    AddRtl;
  if (FWorkspace.SdkPaths.PackagesSourceDir <> '') and DirectoryExists(FWorkspace.SdkPaths.PackagesSourceDir) then
    for Dir in FWorkspace.PackageDirs(True) do
      AddDirectory(Dir, OriginPackages, '');
end;

procedure TSymbolFiles.AddRtl;
var
  Root, ObjPasDir, Dir, Name: string;
  Dirs, ObjPasParts: TStringArray;
begin
  Root := FWorkspace.SdkPaths.RtlSourceDir;
  ObjPasDir := JoinPath(Root, 'objpas');
  ObjPasParts := ListSubdirectories(ObjPasDir);
  Dirs := FWorkspace.RtlDirs;
  for Name in ObjPasParts do
    AppendUniqueDir(Dirs, JoinPath(ObjPasDir, Name));
  for Dir in Dirs do
    AddDirectory(Dir, OriginRtl, '');

  // The RTL declares much in include files: a directory below objpas is named after the unit that includes
  // its files, those in inc belong to these units
  for Name in ObjPasParts do
    AddUnitsOfIncludes(JoinPath(ObjPasDir, Name), [Name], Dirs);
  AddUnitsOfIncludes(JoinPath(Root, 'inc'), ['system', 'sysutils', 'classes'], Dirs);
end;

procedure TSymbolFiles.AddUnitsOfIncludes(const IncludeDir: string; const UnitNames: array of string;
  const Dirs: TStringArray);
var
  Name, FilePath: string;
  IsMatch: Boolean;
  I: Integer;
begin
  IsMatch := False;
  for Name in ListFiles(IncludeDir, '*.inc') do
  begin
    IsMatch := FileContainsNames(JoinPath(IncludeDir, Name), True);
    if IsMatch then
      Break;
  end;
  if not IsMatch then
    Exit;
  for I := 0 to High(UnitNames) do
  begin
    FilePath := FindRtlUnit(UnitNames[I], Dirs);
    if FilePath <> '' then
      Add(FilePath, OriginRtl, '', True);
  end;
end;

function TSymbolFiles.FindRtlUnit(const Name: string; const Dirs: TStringArray): string;
begin
  Result := FindUnitFileInDirs(Dirs, Name);
  if Result <> '' then
    Exit;
  Result := UnitSetFile(FWorkspace.BaseDir, Name);
  if (Result <> '') and (not IsPathInside(Result, FWorkspace.SdkPaths.RtlSourceDir)) then
    Result := '';
end;

{ True when the word Keyword (lower case) starts at Index of the lower-case source Source. }
function IsWordAt(const Source: string; Index: Integer; const Keyword: string): Boolean;
var
  Next: Integer;
begin
  Next := Index + Length(Keyword);
  Result := (Copy(Source, Index, Length(Keyword)) = Keyword) and
    ((Next > Length(Source)) or (Source[Next] in [' ', #9, #10, #13, '{', '(', '/', ';']));
end;

{ The part of the lower-case source Source before its implementation section, all of it without one. }
function TextBeforeImplementation(const Source: string): string;
var
  LineStart, WordStart: Integer;
  HasInterface: Boolean;
begin
  HasInterface := False;
  LineStart := 1;
  while LineStart <= Length(Source) do
  begin
    WordStart := LineStart;
    while (WordStart <= Length(Source)) and IsSpaceOrTab(Source[WordStart]) do
      Inc(WordStart);
    if not HasInterface then
      HasInterface := IsWordAt(Source, WordStart, 'interface')
    else if IsWordAt(Source, WordStart, 'implementation') then
      Exit(Copy(Source, 1, LineStart - 1));
    while (LineStart <= Length(Source)) and (Source[LineStart] <> #10) do
      Inc(LineStart);
    Inc(LineStart);
  end;
  Result := Source;
end;

function TSymbolFiles.FileContainsNames(const FilePath: string; WholeFile: Boolean): Boolean;
var
  Source: string;
begin
  try
    Source := LowerCase(ReadFileTextUtf8(FilePath));
  except
    Exit(False);
  end;
  if not WholeFile then
    Source := TextBeforeImplementation(Source);
  Result := (Pos(FMemberLower, Source) > 0) and ((FContainerLower = '') or (Pos(FContainerLower, Source) > 0));
end;

function TSymbolFiles.MayDeclare(Index: Integer): Boolean;
begin
  Result := FEntries[Index].IsMatch or FileContainsNames(FEntries[Index].UnitFile.FilePath, FAllSections);
end;

end.
