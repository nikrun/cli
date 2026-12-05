unit nik.dap.paths;

{$mode objfpc}{$H+}

{ Bidirectional source path resolution between DAP clients (VS Code) and debuggee DWARF
  information produced by Free Pascal (-gw2 / -gw3). Keeps nik dap free of broken
  relative paths and maps workspace paths <-> DWARF file names cleanly. }
interface

uses
  SysUtils, Classes, nik.types, nik.manifest.types;

type
  TPathFileEntry = record
    BaseName: string;
    FullPath: string;
  end;

  TNikDapPathResolver = class
  private
    FBaseDir: string;
    FProjectDir: string;
    FResolvedProgramPath: string;
    FHasManifest: Boolean;
    FManifestKind: TManifestKind;
    FSearchDirs: TStringArray;
    FIndexBuilt: Boolean;
    FIndexedFiles: array of TPathFileEntry;
    procedure ClearIndex;
    procedure EnsureIndex;
    procedure AddSearchDir(const DirPath: string);
    function ResolveCandidatePath(const RawSrc: string): string;
  public
    constructor Create;
    procedure Configure(const BaseDir: string; const SearchDirs: array of string);
    procedure ConfigureFromContext(const ManifestOverride, ProfileName, ExePath, WorkDir: string);

    function NormalizeEditorPath(const RawPath: string): string;
    function ToDebuggerSourcePath(const EditorPath: string): string;
    function ResolveDwarfSource(const SrcFile, FullSrcFile: string): string;

    property BaseDir: string read FBaseDir;
    property ProjectDir: string read FProjectDir;
    property ResolvedProgramPath: string read FResolvedProgramPath;
    { Whether ConfigureFromContext read a nik.yaml, and what it describes. }
    property HasManifest: Boolean read FHasManifest;
    property ManifestKind: TManifestKind read FManifestKind;
    property SearchDirs: TStringArray read FSearchDirs;
  end;

function FindManifestAboveDir(const StartDir: string): string;

implementation

uses
  LazFileUtils,
  nikrun.rpc.uri,
  nik.paths, nik.platform, nik.compiler.types,
  nik.manifest.io, nik.manifest.resolve, nik.project;

function FindManifestAboveDir(const StartDir: string): string;
var
  Dir, Parent, Found: string;
begin
  Result := '';
  Dir := Trim(StartDir);
  if Dir = '' then
    Exit;
  Dir := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(Dir)));
  while Dir <> '' do
  begin
    Found := ManifestInDir(Dir);
    if Found <> '' then
      Exit(Found);
    Parent := ExcludeTrailingPathDelimiter(ExtractFileDir(Dir));
    if (Parent = '') or (Parent = Dir) then
      Break;
    Dir := Parent;
  end;
end;

function IsIndexedPascalExt(const FileName: string): Boolean;
var
  Ext: string;
begin
  Ext := LowerCase(ExtractFileExt(FileName));
  Result := (Ext = '.pas') or (Ext = '.pp') or (Ext = '.lpr') or
    (Ext = '.dpr') or (Ext = '.inc');
end;

{ TNikDapPathResolver }

constructor TNikDapPathResolver.Create;
begin
  inherited Create;
  FBaseDir := ExcludeTrailingPathDelimiter(GetCurrentDir);
  FProjectDir := '';
  FResolvedProgramPath := '';
  FHasManifest := False;
  FManifestKind := mkProgram;
  FSearchDirs := nil;
  FIndexBuilt := False;
  FIndexedFiles := nil;
end;

procedure TNikDapPathResolver.ClearIndex;
begin
  FIndexBuilt := False;
  FIndexedFiles := nil;
end;

procedure TNikDapPathResolver.AddSearchDir(const DirPath: string);
var
  Normalized: string;
begin
  Normalized := Trim(DirPath);
  if Normalized = '' then
    Exit;
  if (FBaseDir <> '') and (not IsAbsolutePath(Normalized)) then
    Normalized := ResolveRelativePath(FBaseDir, Normalized)
  else
    Normalized := ExpandFileName(NormalizeNativeSeparators(Normalized));
  if DirectoryExists(Normalized) then
    AppendUniqueDir(FSearchDirs, Normalized);
end;

procedure TNikDapPathResolver.Configure(const BaseDir: string; const SearchDirs: array of string);
var
  I: Integer;
begin
  ClearIndex;
  FSearchDirs := nil;
  FProjectDir := '';
  FResolvedProgramPath := '';
  FHasManifest := False;
  FManifestKind := mkProgram;

  if Trim(BaseDir) <> '' then
    FBaseDir := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(Trim(BaseDir))))
  else
    FBaseDir := ExcludeTrailingPathDelimiter(GetCurrentDir);

  AddSearchDir(FBaseDir);
  for I := Low(SearchDirs) to High(SearchDirs) do
    AddSearchDir(SearchDirs[I]);
end;

procedure TNikDapPathResolver.ConfigureFromContext(const ManifestOverride, ProfileName,
  ExePath, WorkDir: string);
var
  ExeDir, EffectiveWorkDir, ManifestPath, EffProfile, EntryDir: string;
  Parsed: TParsedManifest;
  Resolved: TResolvedManifest;
  Dirs: TStringArray;
  I: Integer;
begin
  ClearIndex;
  FSearchDirs := nil;
  FProjectDir := '';
  FResolvedProgramPath := '';
  FHasManifest := False;
  FManifestKind := mkProgram;
  Dirs := nil;

  EffectiveWorkDir := Trim(WorkDir);
  if EffectiveWorkDir <> '' then
    EffectiveWorkDir := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(EffectiveWorkDir)));

  ExeDir := '';
  if Trim(ExePath) <> '' then
    ExeDir := ExcludeTrailingPathDelimiter(ExtractFileDir(ExpandFileName(NormalizeNativeSeparators(Trim(ExePath)))));

  if EffectiveWorkDir <> '' then
    FBaseDir := EffectiveWorkDir
  else if ExeDir <> '' then
    FBaseDir := ExeDir
  else
    FBaseDir := ExcludeTrailingPathDelimiter(GetCurrentDir);

  // Locate nik.yaml explicitly, else walk upward from WorkDir, then ExeDir.
  ManifestPath := '';
  if Trim(ManifestOverride) <> '' then
  begin
    try
      ManifestPath := FindManifestFile(Trim(ManifestOverride));
    except
      ManifestPath := '';
    end;
  end;
  if (ManifestPath = '') and (EffectiveWorkDir <> '') then
    ManifestPath := FindManifestAboveDir(EffectiveWorkDir);
  if (ManifestPath = '') and (ExeDir <> '') then
    ManifestPath := FindManifestAboveDir(ExeDir);

  if (ManifestPath <> '') and FileExists(ManifestPath) then
  begin
    try
      Parsed := LoadManifestFile(ManifestPath);
      EffProfile := Trim(ProfileName);
      if EffProfile = '' then
        EffProfile := 'debug';
      Resolved := ResolveManifestConfig(Parsed, EffProfile,
        GetCompileTimeCpu, GetHostOs, False, False, False);
      FProjectDir := Resolved.ProjectDir;
      FHasManifest := True;
      FManifestKind := Resolved.Kind;
      if EffectiveWorkDir = '' then
        FBaseDir := FProjectDir;

      AppendUniqueDir(Dirs, FProjectDir);
      if Trim(Resolved.Entry) <> '' then
      begin
        EntryDir := ExtractFileDir(ResolveRelativePath(Resolved.ProjectDir, Resolved.Entry));
        AppendUniqueDir(Dirs, EntryDir);
      end;
      for I := 0 to High(Resolved.UnitPaths) do
        AppendUniqueDir(Dirs, ResolveRelativePath(Resolved.ProjectDir, Resolved.UnitPaths[I]));
      for I := 0 to High(Resolved.IncludePaths) do
        AppendUniqueDir(Dirs, ResolveRelativePath(Resolved.ProjectDir, Resolved.IncludePaths[I]));

      if Trim(Resolved.Output) <> '' then
      begin
        if Resolved.Kind = mkLibrary then
          FResolvedProgramPath := ResolveOutputBinaryPath(Resolved.ProjectDir, Resolved.Output, GetHostOs, cakSharedLibrary)
        else
          FResolvedProgramPath := ResolveOutputBinaryPath(Resolved.ProjectDir, Resolved.Output, GetHostOs, cakExecutable);
      end;
    except
      // Best-effort context resolution: fall back to directory search if manifest has errors.
      FProjectDir := '';
      FResolvedProgramPath := '';
      FHasManifest := False;
      FManifestKind := mkProgram;
    end;
  end;

  AddSearchDir(FBaseDir);
  if EffectiveWorkDir <> '' then
    AddSearchDir(EffectiveWorkDir);
  if ExeDir <> '' then
    AddSearchDir(ExeDir);
  for I := 0 to High(Dirs) do
    AddSearchDir(Dirs[I]);
end;

procedure TNikDapPathResolver.EnsureIndex;
var
  I, N: Integer;
  SR: TSearchRec;
  DirPath: string;
begin
  if FIndexBuilt then
    Exit;
  FIndexBuilt := True;
  FIndexedFiles := nil;

  for I := 0 to High(FSearchDirs) do
  begin
    DirPath := FSearchDirs[I];
    if FindFirst(JoinPath(DirPath, '*'), faAnyFile and (not faDirectory), SR) = 0 then
    begin
      try
        repeat
          if IsIndexedPascalExt(SR.Name) then
          begin
            N := Length(FIndexedFiles);
            SetLength(FIndexedFiles, N + 1);
            FIndexedFiles[N].BaseName := ExtractFileName(SR.Name);
            FIndexedFiles[N].FullPath := ExpandFileName(JoinPath(DirPath, SR.Name));
          end;
        until FindNext(SR) <> 0;
      finally
        FindClose(SR);
      end;
    end;
  end;
end;

function TNikDapPathResolver.NormalizeEditorPath(const RawPath: string): string;
var
  Trimmed, Decoded: string;
begin
  Trimmed := Trim(RawPath);
  if Trimmed = '' then
    Exit('');

  if (Length(Trimmed) >= 7) and SameText(Copy(Trimmed, 1, 7), 'file://') then
  begin
    if TryUriToFilePath(Trimmed, Decoded) then
      Trimmed := Decoded;
  end;

  Trimmed := NormalizeNativeSeparators(Trimmed);
  if (FBaseDir <> '') and (not IsAbsolutePath(Trimmed)) then
    Result := ResolveRelativePath(FBaseDir, Trimmed)
  else
    Result := ExpandFileName(Trimmed);
end;

function TNikDapPathResolver.ToDebuggerSourcePath(const EditorPath: string): string;
begin
  Result := NormalizeEditorPath(EditorPath);
end;

function TNikDapPathResolver.ResolveCandidatePath(const RawSrc: string): string;

  { The candidate exists on disk. On a case-insensitive file system (Windows,
    APFS on macOS) it may still carry the spelling of the DWARF name, so an
    exact index match wins and a match that differs only in case gives the
    spelling of the file on disk. }
  function CanonicalDiskPath(const PathCandidate: string): string;
  var
    K: Integer;
    CaseMatch: string;
  begin
    Result := ExpandFileName(PathCandidate);
    CaseMatch := '';
    EnsureIndex;
    for K := 0 to High(FIndexedFiles) do
    begin
      if FIndexedFiles[K].FullPath = Result then
        Exit(FIndexedFiles[K].FullPath);
      if (CaseMatch = '') and SameText(FIndexedFiles[K].FullPath, Result) then
        CaseMatch := FIndexedFiles[K].FullPath;
    end;
    if CaseMatch <> '' then
      Result := CaseMatch;
  end;

var
  Cleaned, Candidate, BaseOnly: string;
  I: Integer;
begin
  Result := '';
  Cleaned := Trim(RawSrc);
  if Cleaned = '' then
    Exit;

  Cleaned := NormalizeNativeSeparators(Cleaned);
  if IsAbsolutePath(Cleaned) or FilenameIsAbsolute(Cleaned) then
  begin
    Candidate := ExpandFileName(Cleaned);
    if FileExists(Candidate) then
      Exit(CanonicalDiskPath(Candidate));
  end
  else
  begin
    if FBaseDir <> '' then
    begin
      Candidate := ResolveRelativePath(FBaseDir, Cleaned);
      if FileExists(Candidate) then
        Exit(CanonicalDiskPath(Candidate));
    end;
    for I := 0 to High(FSearchDirs) do
    begin
      Candidate := ResolveRelativePath(FSearchDirs[I], Cleaned);
      if FileExists(Candidate) then
        Exit(CanonicalDiskPath(Candidate));
    end;
  end;

  BaseOnly := ExtractFileName(Cleaned);
  if BaseOnly = '' then
    Exit;

  EnsureIndex;
  for I := 0 to High(FIndexedFiles) do
  begin
    if SameText(FIndexedFiles[I].BaseName, BaseOnly) and FileExists(FIndexedFiles[I].FullPath) then
      Exit(FIndexedFiles[I].FullPath);
  end;
end;

function TNikDapPathResolver.ResolveDwarfSource(const SrcFile, FullSrcFile: string): string;
begin
  if Trim(FullSrcFile) <> '' then
  begin
    Result := ResolveCandidatePath(FullSrcFile);
    if Result <> '' then
      Exit;
  end;
  if Trim(SrcFile) <> '' then
    Result := ResolveCandidatePath(SrcFile)
  else
    Result := '';
end;

end.
