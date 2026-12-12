unit nik.fetch.cache;

{$mode objfpc}{$H+}

{ Content-addressed local source tree cache for fetched Git commits and archives, independent of
  nik.yaml and dependency graphs. }

interface

uses
  SysUtils;

const
  SOURCE_CACHE_MARKER = '.nik-pkg.json';

type
  { Whether Dir holds a complete cache entry (its marker names Expected, where that matters). }
  TCacheEntryCheck = function(const Dir, Expected: string): Boolean;

  { Manages the content-addressed local source tree cache: staging directories (with leftover cleanup),
    repo slugs, .nik-pkg.json marker metadata, lockfile-guarded atomic publishing across concurrent
    nik processes, and read-only lookups for cached Git commits and archives. }
  TSourceCache = class
  private
    FRootDir: string;
    function RootDir: string;
  public
    { CacheRootDir = '' dynamically uses GetNikrunPkgCacheDir (honors SetNikrunHomeOverride). }
    constructor Create(const CacheRootDir: string = '');

    function NextStagingDir(const Prefix: string): string;
    class function MakeRepoSlug(const NormRepoUrl: string): string;
    function GitRepoBaseDir(const NormRepoUrl: string): string;
    function ArchiveBaseDir: string;
    function ArchiveEntryDir(const Sha256Hex: string): string;

    class procedure WriteMarker(const EntryDir, Integrity, Sha256: string);
    class function ReadMarkerField(const EntryDir, FieldName: string): string;

    class procedure PublishEntry(const StagingDir, FinalDir, Expected: string;
      IsComplete: TCacheEntryCheck);

    function FindGitCommit(const NormRepoUrl, CommitOrPrefix: string;
      out ResolvedCommit40, CacheDir, Integrity: string): Boolean;
    function FindArchive(const ExpectedSha256: string; out CacheDir: string): Boolean;
  end;

function GitCacheEntryIsComplete(const Dir, Expected: string): Boolean;
function ArchiveCacheEntryIsComplete(const Dir, Expected: string): Boolean;
function DefaultSourceCache: TSourceCache;

implementation

uses
  fpjson, jsonparser,
  nik.types, nik.paths, nik.fs, nik.process, nik.sha256;

const
  // Moving a staged entry in takes a moment; a process that waits longer is stuck.
  PublishLockTimeoutMs = 60000;

var
  GStagingSeq: QWord = 0;
  GDefaultSourceCache: TSourceCache = nil;

function DefaultSourceCache: TSourceCache;
begin
  if GDefaultSourceCache = nil then
    GDefaultSourceCache := TSourceCache.Create('');
  Result := GDefaultSourceCache;
end;

function StartsWithCI(const Text, Prefix: string): Boolean;
begin
  Result := (Length(Text) >= Length(Prefix)) and
            SameText(Copy(Text, 1, Length(Prefix)), Prefix);
end;

function IsHexCommitSpec(const Spec: string): Boolean;
var
  S: string;
  I: Integer;
  Ch: Char;
begin
  S := Trim(Spec);
  if (Length(S) < 7) or (Length(S) > 40) then
    Exit(False);
  for I := 1 to Length(S) do
  begin
    Ch := S[I];
    if not (((Ch >= '0') and (Ch <= '9')) or
            ((Ch >= 'a') and (Ch <= 'f')) or
            ((Ch >= 'A') and (Ch <= 'F'))) then
      Exit(False);
  end;
  Result := True;
end;

function NormalizeHexSha256(const Raw: string; out NormHex: string): Boolean;
var
  S: string;
  I: Integer;
  Ch: Char;
begin
  Result := False;
  NormHex := '';
  S := LowerCase(Trim(Raw));
  if StartsWithCI(S, 'sha256-') then
    Delete(S, 1, 7)
  else if StartsWithCI(S, 'sha256:') then
    Delete(S, 1, 7);

  if Length(S) <> 64 then
    Exit;
  for I := 1 to 64 do
  begin
    Ch := S[I];
    if not (((Ch >= '0') and (Ch <= '9')) or ((Ch >= 'a') and (Ch <= 'f'))) then
      Exit;
  end;
  NormHex := S;
  Result := True;
end;

{ TSourceCache }

constructor TSourceCache.Create(const CacheRootDir: string);
begin
  inherited Create;
  FRootDir := CacheRootDir;
end;

function TSourceCache.RootDir: string;
begin
  if FRootDir <> '' then
    Result := FRootDir
  else
    Result := GetNikrunPkgCacheDir;
end;

function TSourceCache.NextStagingDir(const Prefix: string): string;
var
  Base: string;
begin
  Base := RootDir;
  // The rests of nik processes ended by Ctrl+C or a kill go once per process
  if GStagingSeq = 0 then
    DeleteLeftoverWorkDirs(Base, '.staging-');
  Inc(GStagingSeq);
  // The process id right after the marker, as DeleteLeftoverWorkDirs reads it
  Result := JoinPath(Base,
    Format('.staging-%d-%d-%d-%s', [GetProcessID, GetTickCount64, GStagingSeq, Prefix]));
  if DirectoryExists(Result) then
    DeleteDirectoryRecursive(Result);
  EnsureDirExists(Result);
end;

class function TSourceCache.MakeRepoSlug(const NormRepoUrl: string): string;
var
  Clean, HashPart: string;
  SchemePos, I: Integer;
  Ch: Char;
begin
  Clean := NormRepoUrl;
  SchemePos := Pos('://', Clean);
  if SchemePos > 0 then
    Delete(Clean, 1, SchemePos + 2);
  while (Length(Clean) > 0) and (Clean[1] = '/') do
    Delete(Clean, 1, 1);

  Result := '';
  for I := 1 to Length(Clean) do
  begin
    Ch := Clean[I];
    if ((Ch >= 'a') and (Ch <= 'z')) or
       ((Ch >= 'A') and (Ch <= 'Z')) or
       ((Ch >= '0') and (Ch <= '9')) or
       (Ch = '.') or (Ch = '-') then
      Result := Result + LowerCase(Ch)
    else
      Result := Result + '_';
    if Length(Result) >= 44 then
      Break;
  end;
  if Result = '' then
    Result := 'repo';

  HashPart := Copy(Sha256StringHex(RawByteString(NormRepoUrl)), 1, 12);
  Result := Result + '-' + HashPart;
end;

function TSourceCache.GitRepoBaseDir(const NormRepoUrl: string): string;
begin
  Result := JoinPath(JoinPath(RootDir, 'git'), MakeRepoSlug(NormRepoUrl));
end;

function TSourceCache.ArchiveBaseDir: string;
begin
  Result := JoinPath(RootDir, 'archive');
end;

function TSourceCache.ArchiveEntryDir(const Sha256Hex: string): string;
begin
  Result := JoinPath(ArchiveBaseDir, Sha256Hex);
end;

class procedure TSourceCache.WriteMarker(const EntryDir, Integrity, Sha256: string);
var
  Obj: TJSONObject;
  MarkerPath: string;
begin
  MarkerPath := JoinPath(EntryDir, SOURCE_CACHE_MARKER);
  // The package may bring an entry of that name, also a symbolic link: writing through it would change a
  // file outside the cache. DeleteFile removes the link itself.
  SysUtils.DeleteFile(MarkerPath);
  Obj := TJSONObject.Create;
  try
    if Integrity <> '' then
      Obj.Add('integrity', Integrity);
    if Sha256 <> '' then
      Obj.Add('sha256', Sha256);
    WriteFileTextUtf8(MarkerPath, Obj.AsJSON);
  finally
    Obj.Free;
  end;
end;

class function TSourceCache.ReadMarkerField(const EntryDir, FieldName: string): string;
var
  MarkerPath: string;
  Data: TJSONData;
  Obj: TJSONObject;
begin
  Result := '';
  MarkerPath := JoinPath(EntryDir, SOURCE_CACHE_MARKER);
  if not FileExists(MarkerPath) then
    Exit;
  try
    Data := GetJSON(ReadFileTextUtf8(MarkerPath));
    try
      if Data is TJSONObject then
      begin
        Obj := TJSONObject(Data);
        Result := Obj.Get(FieldName, '');
      end;
    finally
      Data.Free;
    end;
  except
    Result := '';
  end;
end;

function GitCacheEntryIsComplete(const Dir, Expected: string): Boolean;
begin
  Result := TSourceCache.ReadMarkerField(Dir, 'integrity') <> '';
end;

function ArchiveCacheEntryIsComplete(const Dir, Expected: string): Boolean;
begin
  Result := SameText(TSourceCache.ReadMarkerField(Dir, 'sha256'), Expected);
end;

class procedure TSourceCache.PublishEntry(const StagingDir, FinalDir, Expected: string;
  IsComplete: TCacheEntryCheck);
var
  Lock: IFileLock;
  Started: QWord;
begin
  EnsureDirExists(ExtractFileDir(FinalDir));
  if IsComplete(FinalDir, Expected) then
    Exit;
  // Another nik process may fetch the same entry: one at a time looks again, clears an incomplete rest and
  // moves its entry in, so that no process deletes an entry another one has just finished.
  Started := GetTickCount64;
  repeat
    Lock := TryLockFile(FinalDir + '.lock');
    if Lock = nil then
    begin
      if GetTickCount64 - Started >= PublishLockTimeoutMs then
        raise ENikError.CreateFmt('Gave up after %d s waiting for another nik process that writes %s.',
          [PublishLockTimeoutMs div 1000, FinalDir]);
      Sleep(50);
    end;
  until Lock <> nil;
  if IsComplete(FinalDir, Expected) then
    Exit;
  if DirectoryExists(FinalDir) then
    DeleteDirectoryRecursive(FinalDir);
  MoveDirectoryAtomic(StagingDir, FinalDir);
end;

{$PUSH}
{$WARN SYMBOL_PLATFORM OFF}
function TSourceCache.FindGitCommit(const NormRepoUrl, CommitOrPrefix: string;
  out ResolvedCommit40, CacheDir, Integrity: string): Boolean;
var
  RepoCacheBase, PrefixLower, CandidateDir, MarkerIntegrity: string;
  Rec: TSearchRec;
begin
  // A short pin must name one commit: two cached commits with that prefix are an error, as in git itself
  Result := False;
  ResolvedCommit40 := '';
  CacheDir := '';
  Integrity := '';

  PrefixLower := LowerCase(Trim(CommitOrPrefix));
  if not IsHexCommitSpec(PrefixLower) then
    Exit;

  RepoCacheBase := GitRepoBaseDir(NormRepoUrl);
  if not DirectoryExists(RepoCacheBase) then
    Exit;

  if Length(PrefixLower) = 40 then
  begin
    CandidateDir := JoinPath(RepoCacheBase, PrefixLower);
    MarkerIntegrity := ReadMarkerField(CandidateDir, 'integrity');
    if MarkerIntegrity <> '' then
    begin
      ResolvedCommit40 := PrefixLower;
      CacheDir := CandidateDir;
      Integrity := MarkerIntegrity;
      Exit(True);
    end;
    Exit(False);
  end;

  if FindFirst(IncludeTrailingPathDelimiter(RepoCacheBase) + AllFilesMask, faDirectory, Rec) = 0 then
  begin
    try
      repeat
        if (Rec.Name = '.') or (Rec.Name = '..') then
          Continue;
        if ((Rec.Attr and faDirectory) <> 0) and (Length(Rec.Name) = 40) and
           StartsWithCI(Rec.Name, PrefixLower) then
        begin
          CandidateDir := IncludeTrailingPathDelimiter(RepoCacheBase) + Rec.Name;
          MarkerIntegrity := ReadMarkerField(CandidateDir, 'integrity');
          if MarkerIntegrity <> '' then
          begin
            if Result then
              raise ENikError.CreateFmt('Commit ''%s'' of Git dependency ''%s'' is ambiguous: it matches the ' +
                'cached commits %s and %s. Pin more digits of the commit.',
                [CommitOrPrefix, NormRepoUrl, ResolvedCommit40, LowerCase(Rec.Name)]);
            ResolvedCommit40 := LowerCase(Rec.Name);
            CacheDir := CandidateDir;
            Integrity := MarkerIntegrity;
            Result := True;
          end;
        end;
      until SysUtils.FindNext(Rec) <> 0;
    finally
      SysUtils.FindClose(Rec);
    end;
  end;
end;
{$POP}

function TSourceCache.FindArchive(const ExpectedSha256: string; out CacheDir: string): Boolean;
var
  NormHex, CandidateDir: string;
begin
  Result := False;
  CacheDir := '';
  if not NormalizeHexSha256(ExpectedSha256, NormHex) then
    Exit;

  CandidateDir := ArchiveEntryDir(NormHex);
  if SameText(ReadMarkerField(CandidateDir, 'sha256'), NormHex) then
  begin
    CacheDir := CandidateDir;
    Result := True;
  end;
end;

finalization
  FreeAndNil(GDefaultSourceCache);

end.
