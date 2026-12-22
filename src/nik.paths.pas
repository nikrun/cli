unit nik.paths;

interface

uses
  SysUtils;

procedure SetNikrunHomeOverride(const Path: string);
function GetUserHomeDir: string;
function GetNikrunHomeDir: string;
function GetNikrunSdkDir: string;
function GetNikrunCompilersDir: string;
function GetNikrunTargetUnitsDir: string;
function GetNikrunCrossToolsDir: string;
function GetNikrunSysrootsDir: string;
function GetNikrunDocsDir: string;
function GetNikrunCacheDir: string;
function GetNikrunPkgCacheDir: string;
function GetNikrunSdkIndexCacheFile: string;
function GetNikrunBinDir: string;
function GetNikrunTemplateFile: string;

function JoinPath(const ABase, ARelative: string): string;
function IsAbsolutePath(const APath: string): Boolean;
function ResolveRelativePath(const ABaseDir, APath: string): string;
{ True when both paths name the same place: '..', separators and relative paths are resolved, a trailing
  separator does not count, case-insensitive on Windows. Links are not followed. An empty path names no place. }
function SamePath(const A, B: string): Boolean;
{ True for Path equal to Base or below it, after '..' and separators are resolved; case-insensitive on
  Windows. Links are not followed. }
function IsPathInside(const Path, Base: string): Boolean;
function NormalizeForwardSlashes(const APath: string): string;
function NormalizeNativeSeparators(const APath: string): string;
function FindExecutableInPath(const AExeName: string): string;
{ The first directory of DirList (separated by PathSeparator, entries in quotes on Windows) that holds
  ExeName, joined with it; '' when none does. Only full paths count: never the current directory, neither
  implicitly first as ExeSearch does on Windows nor through an empty or relative entry such as '.', so a
  program planted in a cloned repository cannot run in place of git. ExeName gets '.exe' on Windows when it
  has no extension. }
function FindExecutableInDirs(const AExeName, ADirList: string): string;

const
  ManifestFileName = 'nik.yaml';
  { Accepted as well; nik.yaml wins when a directory has both. }
  AltManifestFileName = 'nik.yml';

{ The manifest of the project in Dir: nik.yaml, else nik.yml, else ''. }
function ManifestInDir(const Dir: string): string;

{ The manifest of the nearest directory from StartDir upwards, '' when there is none. The search does not
  go up into HomeDir (the user's home directory when not given) or above it: a stray nik.yaml there
  belongs to no project below it. It does check StartDir itself and, outside the home directory, the root. }
function FindManifestUpwards(const StartDir, HomeDir: string): string; overload;
function FindManifestUpwards(const StartDir: string): string; overload;

{ Appends Dir with native separators and without a trailing one unless it is empty or already listed;
  case-insensitive on Windows, exact elsewhere. }
procedure AppendUniqueDir(var Dirs: TStringArray; const Dir: string);

{ True for a single file or directory name that cannot leave its parent directory:
  not empty, not made of dots only, no separators, drive colons, wildcards or control characters. }
function IsSafePathSegment(const AName: string): Boolean;
{ True for a relative path that stays below its base directory: not rooted, no drive,
  no '..' segment. Both '/' and '\' count as separators. }
function IsSafeRelativePath(const APath: string): Boolean;
{ True for a Pascal source file by its extension: .pas, .pp, .lpr or .dpr, in any case. }
function IsPascalSourceFile(const Path: string): Boolean;
{ True for a Pascal source file or an include file (.inc), the files the language server and the
  debugger open. }
function IsPascalSourceOrIncludeFile(const Path: string): Boolean;

type
  TSearchDirectoryStatus = (sdsOk, sdsMissing, sdsNotDirectory);

  TSearchDirectoryCheck = record
    Status: TSearchDirectoryStatus;
    ResolvedPath: string;
    FailingPath: string;
    FailingSegment: string;
    SegmentStartByte: Integer; // 1-based inclusive byte index in RawPath
    SegmentEndByte: Integer;   // 1-based inclusive byte index in RawPath
  end;

{ Walks RawPath relative to BaseDir segment by segment so diagnostics can point at the first missing
  directory or file segment (for example 'azdebuggers' inside 'components/azdebuggers/lazdebuggerfplldb'). }
function InspectSearchDirectoryPath(const BaseDir, RawPath: string): TSearchDirectoryCheck;
function FormatSearchDirectoryMessage(const FieldName, RawPath: string;
  const Check: TSearchDirectoryCheck): string;

{ True when A and B are the same path text, for paths already in one form: case-insensitive on Windows, exact
  elsewhere, nothing is resolved (see SamePath). }
function SamePathText(const A, B: string): Boolean;

implementation

uses
  nik.types;

var
  GNikrunHomeOverride: string = '';

procedure SetNikrunHomeOverride(const Path: string);
begin
  GNikrunHomeOverride := Trim(Path);
end;

function NormalizeNativeSeparators(const APath: string): string;
var
  I: Integer;
begin
  Result := APath;
  for I := 1 to Length(Result) do
  begin
    if (Result[I] = '/') or (Result[I] = '\') then
      Result[I] := DirectorySeparator;
  end;
end;

function NormalizeForwardSlashes(const APath: string): string;
var
  I: Integer;
begin
  Result := APath;
  for I := 1 to Length(Result) do
  begin
    if Result[I] = '\' then
      Result[I] := '/';
  end;
end;

function JoinPath(const ABase, ARelative: string): string;
var
  CleanBase, CleanRel: string;
begin
  if ABase = '' then
    Exit(NormalizeNativeSeparators(ARelative));
  if ARelative = '' then
    Exit(NormalizeNativeSeparators(ABase));

  CleanBase := ExcludeTrailingPathDelimiter(NormalizeNativeSeparators(ABase));
  CleanRel := NormalizeNativeSeparators(ARelative);
  while (Length(CleanRel) > 0) and (CleanRel[1] = DirectorySeparator) do
    Delete(CleanRel, 1, 1);

  Result := CleanBase + DirectorySeparator + CleanRel;
end;

function IsAbsolutePath(const APath: string): Boolean;
var
  S: string;
begin
  S := Trim(APath);
  if S = '' then
    Exit(False);
  if (S[1] = '/') or (S[1] = '\') then
    Exit(True);
  if (Length(S) >= 2) and (S[2] = ':') and
     (((S[1] >= 'A') and (S[1] <= 'Z')) or ((S[1] >= 'a') and (S[1] <= 'z'))) then
    Exit(True);
  Result := False;
end;

function ResolveRelativePath(const ABaseDir, APath: string): string;
var
  Trimmed: string;
begin
  Trimmed := Trim(APath);
  if Trimmed = '' then
    Exit(ABaseDir);
  if IsAbsolutePath(Trimmed) then
    Result := ExpandFileName(NormalizeNativeSeparators(Trimmed))
  else
    Result := ExpandFileName(JoinPath(ABaseDir, Trimmed));
end;

{ Path resolved, with a trailing separator: the form in which two directories compare. }
function ResolvedWithSeparator(const Path: string): string;
begin
  Result := IncludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(Path)));
end;

function SamePath(const A, B: string): Boolean;
begin
  Result := (A <> '') and (B <> '') and SamePathText(ResolvedWithSeparator(A), ResolvedWithSeparator(B));
end;

function IsPathInside(const Path, Base: string): Boolean;
var
  P, B: string;
begin
  P := ResolvedWithSeparator(Path);
  B := ResolvedWithSeparator(Base);
  Result := (Length(P) >= Length(B)) and SamePathText(Copy(P, 1, Length(B)), B);
end;

{ A directory given from the root: 'C:\x', 'C:/x' or '\\server\share' on Windows ('C:x' and '\x' depend on
  the current directory or drive), '/x' elsewhere. }
function IsFullDirectory(const ADir: string): Boolean;
begin
  {$IFDEF WINDOWS}
  Result := ((Length(ADir) >= 3) and (ADir[2] = ':') and (ADir[3] in ['\', '/']) and
    (UpCase(ADir[1]) in ['A'..'Z'])) or (Copy(ADir, 1, 2) = '\\') or (Copy(ADir, 1, 2) = '//');
  {$ELSE}
  Result := (ADir <> '') and (ADir[1] = '/');
  {$ENDIF}
end;

function FindExecutableInDirs(const AExeName, ADirList: string): string;
var
  ExeToFind, Rest, Dir, Candidate: string;
  P: Integer;
begin
  Result := '';
  ExeToFind := AExeName;
  {$IFDEF WINDOWS}
  if ExtractFileExt(ExeToFind) = '' then
    ExeToFind := ExeToFind + '.exe';
  {$ENDIF}
  Rest := ADirList;
  while Rest <> '' do
  begin
    P := Pos(PathSeparator, Rest);
    if P = 0 then
      P := Length(Rest) + 1;
    Dir := Copy(Rest, 1, P - 1);
    Delete(Rest, 1, P);
    {$IFDEF WINDOWS}
    if (Length(Dir) >= 2) and (Dir[1] = '"') and (Dir[Length(Dir)] = '"') then
      Dir := Copy(Dir, 2, Length(Dir) - 2);
    {$ENDIF}
    if not IsFullDirectory(Dir) then
      Continue;
    Candidate := IncludeTrailingPathDelimiter(Dir) + ExeToFind;
    if FileExists(Candidate) then
      Exit(Candidate);
  end;
end;

function FindExecutableInPath(const AExeName: string): string;
begin
  Result := FindExecutableInDirs(AExeName, SysUtils.GetEnvironmentVariable('PATH'));
end;

function IsSafePathSegment(const AName: string): Boolean;
var
  I: Integer;
  OnlyDots: Boolean;
begin
  Result := False;
  if (AName = '') or (AName <> Trim(AName)) then
    Exit;

  OnlyDots := True;
  for I := 1 to Length(AName) do
  begin
    if AName[I] <> '.' then
      OnlyDots := False;
    if (AName[I] < #32) or (AName[I] in ['/', '\', ':', '*', '?', '"', '<', '>', '|']) then
      Exit;
  end;
  Result := not OnlyDots;
end;

function IsSafeRelativePath(const APath: string): Boolean;
var
  Norm, Seg: string;
  I, StartIdx: Integer;
begin
  Result := False;
  if (Trim(APath) = '') or IsAbsolutePath(APath) then
    Exit;

  Norm := NormalizeForwardSlashes(APath);
  StartIdx := 1;
  for I := 1 to Length(Norm) + 1 do
  begin
    if (I > Length(Norm)) or (Norm[I] = '/') then
    begin
      Seg := Copy(Norm, StartIdx, I - StartIdx);
      if (Seg = '..') or (Pos(':', Seg) > 0) then
        Exit;
      StartIdx := I + 1;
    end
    else if Norm[I] < #32 then
      Exit;
  end;
  Result := True;
end;

function GetUserHomeDir: string;
begin
{$IFDEF WINDOWS}
  Result := SysUtils.GetEnvironmentVariable('USERPROFILE');
  if Result = '' then
  begin
    if (SysUtils.GetEnvironmentVariable('HOMEDRIVE') <> '') and (SysUtils.GetEnvironmentVariable('HOMEPATH') <> '') then
      Result := SysUtils.GetEnvironmentVariable('HOMEDRIVE') + SysUtils.GetEnvironmentVariable('HOMEPATH');
  end;
  if Result = '' then
    Result := SysUtils.GetEnvironmentVariable('HOME');
{$ELSE}
  Result := SysUtils.GetEnvironmentVariable('HOME');
{$ENDIF}
  if Result = '' then
    Result := ExcludeTrailingPathDelimiter(GetUserDir);
  if Result = '' then
    raise ENikError.Create('Unable to determine current user home directory.');
end;

function GetNikrunHomeDir: string;
var
  EnvHome: string;
begin
  if GNikrunHomeOverride <> '' then
    Exit(ExpandFileName(NormalizeNativeSeparators(GNikrunHomeOverride)));

  EnvHome := Trim(SysUtils.GetEnvironmentVariable(ENV_NIKRUN_HOME));
  if EnvHome <> '' then
    Exit(ExpandFileName(NormalizeNativeSeparators(EnvHome)));

  Result := JoinPath(GetUserHomeDir, '.nikrun');
end;

function GetNikrunSdkDir: string;
begin
  Result := JoinPath(GetNikrunHomeDir, 'sdk');
end;

function GetNikrunCompilersDir: string;
begin
  Result := JoinPath(GetNikrunSdkDir, 'compilers');
end;

function GetNikrunTargetUnitsDir: string;
begin
  Result := JoinPath(GetNikrunSdkDir, 'targetunits');
end;

function GetNikrunCrossToolsDir: string;
begin
  Result := JoinPath(GetNikrunSdkDir, 'crosstools');
end;

function GetNikrunSysrootsDir: string;
begin
  Result := JoinPath(GetNikrunSdkDir, 'sysroots');
end;

function GetNikrunDocsDir: string;
begin
  Result := JoinPath(GetNikrunSdkDir, 'docs');
end;

function GetNikrunCacheDir: string;
begin
  Result := JoinPath(GetNikrunHomeDir, 'cache');
end;

function GetNikrunPkgCacheDir: string;
begin
  Result := JoinPath(GetNikrunCacheDir, 'pkg');
end;

function ManifestInDir(const Dir: string): string;
begin
  Result := JoinPath(Dir, ManifestFileName);
  if FileExists(Result) then
    Exit;
  Result := JoinPath(Dir, AltManifestFileName);
  if FileExists(Result) then
    Exit;
  Result := '';
end;

function SamePathText(const A, B: string): Boolean;
begin
  {$IFDEF WINDOWS}
  Result := SameText(A, B);
  {$ELSE}
  Result := A = B;
  {$ENDIF}
end;

{ Dir without a trailing separator, except for a root such as '/' or 'C:\'. }
function DirWithoutTrailingSeparator(const Dir: string): string;
begin
  Result := ExcludeTrailingPathDelimiter(Dir);
  if (Result = '') or (Result[Length(Result)] = DriveSeparator) then
    Result := IncludeTrailingPathDelimiter(Result);
end;

function FindManifestUpwards(const StartDir, HomeDir: string): string;
var
  Dir, Parent, Home: string;
begin
  Result := '';
  if Trim(StartDir) = '' then
    Exit;
  Dir := DirWithoutTrailingSeparator(ExpandFileName(NormalizeNativeSeparators(Trim(StartDir))));
  Home := '';
  if Trim(HomeDir) <> '' then
    Home := DirWithoutTrailingSeparator(ExpandFileName(NormalizeNativeSeparators(Trim(HomeDir))));
  while True do
  begin
    Result := ManifestInDir(Dir);
    if Result <> '' then
      Exit;
    if (Home <> '') and SamePathText(Dir, Home) then
      Exit;
    Parent := DirWithoutTrailingSeparator(ExtractFileDir(ExcludeTrailingPathDelimiter(Dir)));
    if (Parent = '') or SamePathText(Parent, Dir) or ((Home <> '') and SamePathText(Parent, Home)) then
      Exit;
    Dir := Parent;
  end;
end;

function FindManifestUpwards(const StartDir: string): string;
var
  Home: string;
begin
  try
    Home := GetUserHomeDir;
  except
    on ENikError do
      Home := '';
  end;
  Result := FindManifestUpwards(StartDir, Home);
end;

procedure AppendUniqueDir(var Dirs: TStringArray; const Dir: string);
var
  Clean: string;
  I, N: Integer;
begin
  Clean := ExcludeTrailingPathDelimiter(NormalizeNativeSeparators(Trim(Dir)));
  if Clean = '' then
    Exit;
  for I := 0 to High(Dirs) do
    if SamePathText(Dirs[I], Clean) then
      Exit;
  N := Length(Dirs);
  SetLength(Dirs, N + 1);
  Dirs[N] := Clean;
end;

function GetNikrunSdkIndexCacheFile: string;
begin
  Result := JoinPath(GetNikrunCacheDir, 'sdk-index.json');
end;

function GetNikrunBinDir: string;
begin
  Result := JoinPath(GetNikrunHomeDir, 'bin');
end;

function GetNikrunTemplateFile: string;
begin
  Result := JoinPath(GetNikrunHomeDir, 'template.yaml');
end;

function IsPascalSourceFile(const Path: string): Boolean;
var
  Ext: string;
begin
  Ext := LowerCase(ExtractFileExt(Path));
  Result := (Ext = '.pas') or (Ext = '.pp') or (Ext = '.lpr') or (Ext = '.dpr');
end;

function IsPascalSourceOrIncludeFile(const Path: string): Boolean;
begin
  Result := IsPascalSourceFile(Path) or SameText(ExtractFileExt(Path), '.inc');
end;

function IsPathSepChar(Ch: Char): Boolean;
begin
  Result := (Ch = '/') or (Ch = '\');
end;

function HasParentRefSegment(const RawPath: string; FirstByte, LastByte: Integer): Boolean;
var
  I, SegStart, SegLen: Integer;
begin
  Result := False;
  I := FirstByte;
  while I <= LastByte do
  begin
    while (I <= LastByte) and IsPathSepChar(RawPath[I]) do
      Inc(I);
    if I > LastByte then
      Break;
    SegStart := I;
    while (I <= LastByte) and (not IsPathSepChar(RawPath[I])) do
      Inc(I);
    SegLen := I - SegStart;
    if (SegLen = 2) and (RawPath[SegStart] = '.') and (RawPath[SegStart + 1] = '.') then
      Exit(True);
  end;
end;

function InspectSearchDirectoryPath(const BaseDir, RawPath: string): TSearchDirectoryCheck;
var
  FirstByte, LastByte, PosIdx, SegStart, SegEnd, SlashCount: Integer;
  CurDir, NextDir, Seg: string;

  procedure FailAt(Status: TSearchDirectoryStatus; const PathValue, SegmentText: string;
    StartByte, EndByte: Integer);
  begin
    Result.Status := Status;
    Result.FailingPath := PathValue;
    Result.FailingSegment := SegmentText;
    Result.SegmentStartByte := StartByte;
    Result.SegmentEndByte := EndByte;
  end;

  function CheckStep(const Candidate, SegmentText: string; StartByte, EndByte: Integer): Boolean;
  begin
    if DirectoryExists(Candidate) then
    begin
      CurDir := Candidate;
      Exit(True);
    end;
    if FileExists(Candidate) then
      FailAt(sdsNotDirectory, Candidate, SegmentText, StartByte, EndByte)
    else
      FailAt(sdsMissing, Candidate, SegmentText, StartByte, EndByte);
    Result := False;
  end;

begin
  Result := Default(TSearchDirectoryCheck);
  Result.Status := sdsOk;

  FirstByte := 1;
  LastByte := Length(RawPath);
  while (FirstByte <= LastByte) and (RawPath[FirstByte] in [' ', #9]) do
    Inc(FirstByte);
  while (LastByte >= FirstByte) and (RawPath[LastByte] in [' ', #9]) do
    Dec(LastByte);

  Result.ResolvedPath := ResolveRelativePath(BaseDir, RawPath);
  if FirstByte > LastByte then
  begin
    if DirectoryExists(Result.ResolvedPath) then
      Exit;
    if FileExists(Result.ResolvedPath) then
      FailAt(sdsNotDirectory, Result.ResolvedPath, '', 1, 0)
    else
      FailAt(sdsMissing, Result.ResolvedPath, '', 1, 0);
    Exit;
  end;

  if (not HasParentRefSegment(RawPath, FirstByte, LastByte)) and DirectoryExists(Result.ResolvedPath) then
    Exit;

  // Determine root/anchor directory and starting byte for segment traversal
  if (LastByte >= FirstByte + 1) and IsPathSepChar(RawPath[FirstByte]) and IsPathSepChar(RawPath[FirstByte + 1]) then
  begin
    // UNC prefix: \\server\share
    PosIdx := FirstByte + 2;
    SlashCount := 0;
    while PosIdx <= LastByte do
    begin
      if IsPathSepChar(RawPath[PosIdx]) then
      begin
        Inc(SlashCount);
        if SlashCount = 2 then
          Break;
        while (PosIdx + 1 <= LastByte) and IsPathSepChar(RawPath[PosIdx + 1]) do
          Inc(PosIdx);
      end;
      Inc(PosIdx);
    end;
    SegEnd := PosIdx;
    if SegEnd > LastByte then
      SegEnd := LastByte;
    while (SegEnd > FirstByte + 1) and IsPathSepChar(RawPath[SegEnd]) do
      Dec(SegEnd);
    Seg := Copy(RawPath, FirstByte, SegEnd - FirstByte + 1);
    NextDir := NormalizeNativeSeparators(Seg);
    if not CheckStep(NextDir, Seg, FirstByte, SegEnd) then
      Exit;
    PosIdx := SegEnd + 1;
  end
  else if (LastByte >= FirstByte + 1) and (RawPath[FirstByte + 1] = ':') and
          (((RawPath[FirstByte] >= 'A') and (RawPath[FirstByte] <= 'Z')) or
           ((RawPath[FirstByte] >= 'a') and (RawPath[FirstByte] <= 'z'))) then
  begin
    // Windows drive prefix: C:\ or C:/ or C:
    Seg := Copy(RawPath, FirstByte, 2);
    if (FirstByte + 2 <= LastByte) and IsPathSepChar(RawPath[FirstByte + 2]) then
    begin
      NextDir := Seg + DirectorySeparator;
      PosIdx := FirstByte + 3;
    end
    else
    begin
      NextDir := DirWithoutTrailingSeparator(ExpandFileName(Seg));
      PosIdx := FirstByte + 2;
    end;
    if not CheckStep(NextDir, Seg, FirstByte, FirstByte + 1) then
      Exit;
  end
  else if IsPathSepChar(RawPath[FirstByte]) then
  begin
    // Rooted slash path: /...
    Seg := Copy(RawPath, FirstByte, 1);
    NextDir := DirWithoutTrailingSeparator(ExpandFileName(DirectorySeparator));
    if not CheckStep(NextDir, Seg, FirstByte, FirstByte) then
      Exit;
    PosIdx := FirstByte + 1;
  end
  else
  begin
    if Trim(BaseDir) <> '' then
      CurDir := DirWithoutTrailingSeparator(ExpandFileName(NormalizeNativeSeparators(BaseDir)))
    else
      CurDir := DirWithoutTrailingSeparator(GetCurrentDir);
    PosIdx := FirstByte;
  end;

  while PosIdx <= LastByte do
  begin
    while (PosIdx <= LastByte) and IsPathSepChar(RawPath[PosIdx]) do
      Inc(PosIdx);
    if PosIdx > LastByte then
      Break;

    SegStart := PosIdx;
    while (PosIdx <= LastByte) and (not IsPathSepChar(RawPath[PosIdx])) do
      Inc(PosIdx);
    SegEnd := PosIdx - 1;
    Seg := Copy(RawPath, SegStart, SegEnd - SegStart + 1);

    if Seg = '.' then
      NextDir := CurDir
    else if Seg = '..' then
      NextDir := DirWithoutTrailingSeparator(ExpandFileName(JoinPath(CurDir, '..')))
    else
      NextDir := JoinPath(CurDir, Seg);

    if not CheckStep(NextDir, Seg, SegStart, SegEnd) then
      Exit;
  end;
end;

{$push}{$warn 6018 off}
function FormatSearchDirectoryMessage(const FieldName, RawPath: string;
  const Check: TSearchDirectoryCheck): string;
var
  FirstByte, LastByte: Integer;
  Trimmed: string;
  WholePath: Boolean;
begin
  FirstByte := 1;
  LastByte := Length(RawPath);
  while (FirstByte <= LastByte) and (RawPath[FirstByte] in [' ', #9]) do
    Inc(FirstByte);
  while (LastByte >= FirstByte) and (RawPath[LastByte] in [' ', #9]) do
    Dec(LastByte);
  if FirstByte <= LastByte then
    Trimmed := Copy(RawPath, FirstByte, LastByte - FirstByte + 1)
  else
    Trimmed := '';
  WholePath := (Check.SegmentStartByte = FirstByte) and (Check.SegmentEndByte = LastByte);

  case Check.Status of
    sdsOk:
      Result := '';
    sdsMissing:
      if WholePath or (Check.FailingSegment = '') then
        Result := Format('Search path `%s` in `%s` does not exist.', [Trimmed, FieldName])
      else
        Result := Format('Directory `%s` does not exist in `%s` entry `%s`.',
          [Check.FailingSegment, FieldName, Trimmed]);
    sdsNotDirectory:
      if WholePath or (Check.FailingSegment = '') then
        Result := Format('Search path `%s` in `%s` is a file, not a directory.', [Trimmed, FieldName])
      else
        Result := Format('Search path `%s` in `%s` points to a file, not a directory (`%s`).',
          [Trimmed, FieldName, Check.FailingSegment]);
  else
    raise ENikError.CreateFmt('Unsupported TSearchDirectoryStatus ordinal: %d', [Ord(Check.Status)]);
  end;
end;
{$pop}

end.
