unit nik.pkg.fetch;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, nik.types, nik.pkg.types, nik.pkg.semver;

function InspectGitRepository(const ANormRepoUrl: string; Quiet: Boolean = True): TGitRepoInspection;

function IsRepoLocalGitVariable(const EnvEntry: string): Boolean;

{ The directory that holds the cached commits of one Git repository, one subdirectory per full commit. }
function GetGitRepoCacheBaseDir(const ANormRepoUrl: string): string;

function FindCachedGitPackageDir(const ANormRepoUrl, ACommitOrPrefix: string;
  out AResolvedCommit40, ACacheDir, AIntegrity: string): Boolean;

{ Fetches the commit into the package cache unless it is there. A cached tree counts with the hash recorded
  when it was fetched, or, with Rehash, with the hash of the tree as it is now. }
procedure EnsureGitPackageCached(const ANormRepoUrl, ACommitOrPrefix, AExpectedIntegrity: string;
  out AResolvedCommit40, ACacheDir, AActualIntegrity: string; Quiet: Boolean = True; Rehash: Boolean = False);

function FindCachedArchiveDir(const AExpectedSha256: string; out ACacheDir: string): Boolean;

type
  { Whether Dir holds a complete cache entry (its marker names Expected, where that matters). }
  TCacheEntryCheck = function(const Dir, Expected: string): Boolean;

{ Moves the filled StagingDir to FinalDir, unless FinalDir already holds a complete entry, also one another
  nik process finished meanwhile. }
procedure PublishCacheEntry(const StagingDir, FinalDir, Expected: string; IsComplete: TCacheEntryCheck);

procedure EnsureArchivePackageCached(const ASourceUrlOrLocalPath: string; AIsLocalFile: Boolean;
  const AExpectedSha256: string; out AActualSha256, ACacheDir: string; Quiet: Boolean = True);

type
  { Unpacks Archive into Dest, as ExtractPackageArchive does. }
  TArchiveExtractor = procedure(const Archive, Dest: string; StripSingleRoot: Boolean);

{ EnsureArchivePackageCached with the extractor to unpack with. }
procedure CacheArchivePackage(const Source: string; IsLocalFile: Boolean; const ExpectedSha256: string;
  Extract: TArchiveExtractor; out ActualSha256, CacheDir: string; Quiet: Boolean = True);

{ Unpacks the forge archive of a commit (one folder <repo>-<40 hex digits>) into StagingTreeDir without that
  folder. False, with StagingTreeDir left empty, when Archive is no archive or its folder does not confirm the
  full id of CommitOrPrefix. }
function UnpackForgeArchive(const Archive, CommitOrPrefix, StagingTreeDir: string; Extract: TArchiveExtractor;
  out FullCommit40: string): Boolean;

implementation

uses
  fpjson, jsonparser,
  nik.paths, nik.process, nik.process.runner, nik.fs, nik.http, nik.download, nik.log, nik.sha256, nik.archive, nik.pkg.lock;

var
  GStagingSeq: QWord = 0;

function NextStagingDir(const APrefix: string): string;
begin
  // The rests of nik processes ended by Ctrl+C or a kill go once per process
  if GStagingSeq = 0 then
    DeleteLeftoverWorkDirs(GetNikrunPkgCacheDir, '.staging-');
  Inc(GStagingSeq);
  // The process id right after the marker, as DeleteLeftoverWorkDirs reads it
  Result := JoinPath(GetNikrunPkgCacheDir,
    Format('.staging-%d-%d-%d-%s', [GetProcessID, GetTickCount64, GStagingSeq, APrefix]));
  if DirectoryExists(Result) then
    DeleteDirectoryRecursive(Result);
  EnsureDirExists(Result);
end;

function MakeRepoSlug(const ANormRepoUrl: string): string;
var
  Clean, HashPart: string;
  SchemePos, I: Integer;
  Ch: Char;
begin
  Clean := ANormRepoUrl;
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

  HashPart := Copy(Sha256StringHex(RawByteString(ANormRepoUrl)), 1, 12);
  Result := Result + '-' + HashPart;
end;

function GetGitRepoCacheBaseDir(const ANormRepoUrl: string): string;
begin
  Result := JoinPath(JoinPath(GetNikrunPkgCacheDir, 'git'), MakeRepoSlug(ANormRepoUrl));
end;

procedure WriteMarkerFile(const ACacheDir, AIntegrity, ASha256: string);
var
  Obj: TJSONObject;
  MarkerPath: string;
begin
  MarkerPath := JoinPath(ACacheDir, NIK_PKG_MARKER);
  // The package may bring an entry of that name, also a symbolic link: writing through it would change a
  // file outside the cache. DeleteFile removes the link itself.
  SysUtils.DeleteFile(MarkerPath);
  Obj := TJSONObject.Create;
  try
    if AIntegrity <> '' then
      Obj.Add('integrity', AIntegrity);
    if ASha256 <> '' then
      Obj.Add('sha256', ASha256);
    WriteFileTextUtf8(MarkerPath, Obj.AsJSON);
  finally
    Obj.Free;
  end;
end;

function ReadMarkerField(const ACacheDir, AField: string): string;
var
  MarkerPath: string;
  Data: TJSONData;
  Obj: TJSONObject;
begin
  Result := '';
  MarkerPath := JoinPath(ACacheDir, NIK_PKG_MARKER);
  if not FileExists(MarkerPath) then
    Exit;
  try
    Data := GetJSON(ReadFileTextUtf8(MarkerPath));
    try
      if Data is TJSONObject then
      begin
        Obj := TJSONObject(Data);
        Result := Obj.Get(AField, '');
      end;
    finally
      Data.Free;
    end;
  except
    Result := '';
  end;
end;

procedure UpsertRemoteRef(var ARefs: TGitRemoteRefArray; const ASha, ARefName: string; APeeled: Boolean);
var
  I, N: Integer;
  CleanRef, ShortStr: string;
  IsTag, IsBranch: Boolean;
  ParsedVer: TSemVer;
begin
  if Length(ASha) <> 40 then
    Exit;

  CleanRef := Trim(ARefName);
  if APeeled then
  begin
    for I := 0 to High(ARefs) do
      if ARefs[I].RefName = CleanRef then
      begin
        ARefs[I].CommitSha := LowerCase(ASha);
        Exit;
      end;
  end;

  for I := 0 to High(ARefs) do
    if ARefs[I].RefName = CleanRef then
      Exit;

  IsTag := StartsWithCI(CleanRef, 'refs/tags/');
  IsBranch := StartsWithCI(CleanRef, 'refs/heads/');
  if IsTag then
    ShortStr := Copy(CleanRef, Length('refs/tags/') + 1, MaxInt)
  else if IsBranch then
    ShortStr := Copy(CleanRef, Length('refs/heads/') + 1, MaxInt)
  else
    ShortStr := CleanRef;

  N := Length(ARefs);
  SetLength(ARefs, N + 1);
  ARefs[N] := Default(TGitRemoteRef);
  ARefs[N].RefName := CleanRef;
  ARefs[N].ShortName := ShortStr;
  ARefs[N].CommitSha := LowerCase(ASha);
  ARefs[N].IsTag := IsTag;
  ARefs[N].IsBranch := IsBranch;
  if IsTag and TryParseSemVer(ShortStr, ParsedVer, True) then
  begin
    ARefs[N].HasSemVer := True;
    ARefs[N].SemVer := ParsedVer;
  end;
end;

procedure FinalizeRepoInspection(var AInfo: TGitRepoInspection);
var
  I: Integer;
  BestSet: Boolean;
begin
  BestSet := False;
  for I := 0 to High(AInfo.Refs) do
  begin
    if AInfo.Refs[I].RefName = 'HEAD' then
      AInfo.HeadCommit := AInfo.Refs[I].CommitSha;

    if AInfo.Refs[I].IsTag and AInfo.Refs[I].HasSemVer and (AInfo.Refs[I].SemVer.PreRelease = '') then
    begin
      if (not BestSet) or (CompareSemVer(AInfo.Refs[I].SemVer, AInfo.LatestSemVer) > 0) then
      begin
        BestSet := True;
        AInfo.HasLatestSemVer := True;
        AInfo.LatestSemVer := AInfo.Refs[I].SemVer;
        AInfo.LatestSemVerCommit := AInfo.Refs[I].CommitSha;
      end;
    end;
  end;

  if (AInfo.DefaultBranch <> '') and (AInfo.HeadCommit = '') then
  begin
    for I := 0 to High(AInfo.Refs) do
      if AInfo.Refs[I].IsBranch and (AInfo.Refs[I].ShortName = AInfo.DefaultBranch) then
      begin
        AInfo.HeadCommit := AInfo.Refs[I].CommitSha;
        Break;
      end;
  end;
end;

procedure ExtractSymrefDefaultBranch(const ACaps: string; var ADefaultBranch: string);
const
  KEY = 'symref=HEAD:refs/heads/';
var
  P, EndPos: Integer;
  Sub: string;
begin
  P := Pos(KEY, ACaps);
  if P <= 0 then
    Exit;
  Sub := Copy(ACaps, P + Length(KEY), MaxInt);
  EndPos := 1;
  while (EndPos <= Length(Sub)) and (Sub[EndPos] <> ' ') and (Sub[EndPos] <> #9) and
        (Sub[EndPos] <> #10) and (Sub[EndPos] <> #13) and (Sub[EndPos] <> #0) do
    Inc(EndPos);
  ADefaultBranch := Copy(Sub, 1, EndPos - 1);
end;

{ Reads the ref advertisement of a smart HTTP server into AInfo. Only a complete answer counts: the service
  line, its flush, the refs and a closing flush that ends the body. Anything else (an answer that breaks off,
  a lone flush from a proxy) returns False and leaves AInfo as it was, so no half-read ref stays behind. }
function ParseGitSmartHttpRefs(const ABody: string; var AInfo: TGitRepoInspection): Boolean;
var
  PosIdx, BodyLen, PktLen, Code, SpacePos, NulPos, Flushes: Integer;
  HexLen, Payload, ShaStr, Rest, RefPart, CapsPart: string;
  SawService, Peeled: Boolean;
  Parsed: TGitRepoInspection;
begin
  Result := False;
  Parsed := AInfo;
  SawService := False;
  Flushes := 0;
  BodyLen := Length(ABody);
  PosIdx := 1;

  while PosIdx + 3 <= BodyLen do
  begin
    HexLen := Copy(ABody, PosIdx, 4);
    Val('$' + HexLen, PktLen, Code);
    if Code <> 0 then
      Exit(False);

    if PktLen = 0 then
    begin
      if not SawService then
        Exit(False);
      Inc(Flushes);
      Inc(PosIdx, 4);
      Continue;
    end;

    if (PktLen < 4) or (PosIdx + PktLen - 1 > BodyLen) or (Flushes > 1) then
      Exit(False);

    Payload := Copy(ABody, PosIdx + 4, PktLen - 4);
    Inc(PosIdx, PktLen);

    while (Length(Payload) > 0) and ((Payload[Length(Payload)] = #10) or (Payload[Length(Payload)] = #13)) do
      Delete(Payload, Length(Payload), 1);

    if not SawService then
    begin
      if Payload <> '# service=git-upload-pack' then
        Exit(False);
      SawService := True;
      Continue;
    end;

    if Flushes = 0 then
      Exit(False);

    if Payload = '' then
      Continue;

    NulPos := Pos(#0, Payload);
    if NulPos > 0 then
    begin
      CapsPart := Copy(Payload, NulPos + 1, MaxInt);
      ExtractSymrefDefaultBranch(CapsPart, Parsed.DefaultBranch);
      Payload := Copy(Payload, 1, NulPos - 1);
    end;

    SpacePos := Pos(' ', Payload);
    if SpacePos <> 41 then
      Continue;

    ShaStr := Copy(Payload, 1, 40);
    if not IsHexCommitSpecifier(ShaStr) then
      Continue;

    Rest := Trim(Copy(Payload, 42, MaxInt));
    Peeled := False;
    if (Length(Rest) > 3) and (Copy(Rest, Length(Rest) - 2, 3) = '^{}') then
    begin
      Peeled := True;
      RefPart := Copy(Rest, 1, Length(Rest) - 3);
    end
    else
      RefPart := Rest;

    UpsertRemoteRef(Parsed.Refs, ShaStr, RefPart, Peeled);
  end;

  // Complete: the refs closed with a flush, and nothing (not even a broken length) after it
  if (Flushes <> 2) or (PosIdx <> BodyLen + 1) then
    Exit(False);
  AInfo := Parsed;
  Result := True;
end;

// Variables that bind git to one repository ('git rev-parse --local-env-vars'). Inherited from a Git hook
// or alias they would make git act on the caller's repository instead of nik's staging directory.
const
  RepoLocalGitVariables: array[0..14] of string = (
    'GIT_ALTERNATE_OBJECT_DIRECTORIES', 'GIT_CONFIG', 'GIT_CONFIG_PARAMETERS', 'GIT_CONFIG_COUNT',
    'GIT_OBJECT_DIRECTORY', 'GIT_DIR', 'GIT_WORK_TREE', 'GIT_IMPLICIT_WORK_TREE', 'GIT_GRAFT_FILE',
    'GIT_INDEX_FILE', 'GIT_NO_REPLACE_OBJECTS', 'GIT_REPLACE_REF_BASE', 'GIT_PREFIX', 'GIT_SHALLOW_FILE',
    'GIT_COMMON_DIR');

function IsRepoLocalGitVariable(const EnvEntry: string): Boolean;
var
  EqPos, I: Integer;
  Name: string;
begin
  Result := False;
  EqPos := Pos('=', EnvEntry);
  if EqPos <= 1 then
    Exit;
  Name := Copy(EnvEntry, 1, EqPos - 1);
  for I := Low(RepoLocalGitVariables) to High(RepoLocalGitVariables) do
    {$IFDEF WINDOWS}
    if SameText(Name, RepoLocalGitVariables[I]) then
    {$ELSE}
    if Name = RepoLocalGitVariables[I] then
    {$ENDIF}
      Exit(True);
end;

function RunGitCapture(const AWorkDir: string; const AArgs: array of string;
  out AStdOut, AStdErr: string): Integer;
const
  GitTimeoutMs = 30 * 60 * 1000;
var
  Runner: TProcessRunner;
  GitBin: string;
  Request: TProcessRequest;
  Ran: TProcessOutput;
  I, N: Integer;
begin
  AStdOut := '';
  AStdErr := '';
  Runner := ProcessRunner;
  GitBin := Runner.FindProgram('git');
  if GitBin = '' then
    raise ENikError.Create('Git executable not found in PATH (required for non-HTTP or custom Git servers).');

  Request := NewProcessRequest(GitBin, ['-c', 'core.autocrlf=false', '-c', 'credential.interactive=never']);
  AddProcessArguments(Request, AArgs);
  Request.WorkDir := AWorkDir;

  // Copy the environment without repository bindings, and never prompt (GIT_TERMINAL_PROMPT=0)
  for I := 1 to GetEnvironmentVariableCount do
    if not IsRepoLocalGitVariable(GetEnvironmentString(I)) then
    begin
      N := Length(Request.Environment);
      SetLength(Request.Environment, N + 1);
      Request.Environment[N] := GetEnvironmentString(I);
    end;
  N := Length(Request.Environment);
  SetLength(Request.Environment, N + 1);
  Request.Environment[N] := 'GIT_TERMINAL_PROMPT=0';
  // Neither does ssh: a host key or password prompt fails instead of waiting. A command the user set
  // stays theirs.
  if (SysUtils.GetEnvironmentVariable('GIT_SSH_COMMAND') = '') and
     (SysUtils.GetEnvironmentVariable('GIT_SSH') = '') then
  begin
    SetLength(Request.Environment, N + 2);
    Request.Environment[N + 1] := 'GIT_SSH_COMMAND=ssh -o BatchMode=yes';
  end;
  // A clone or fetch that hangs (a stalled connection, a prompt nobody sees) ends after all
  Request.TimeoutMs := GitTimeoutMs;

  Ran := Runner.Run(Request);
  AStdOut := Ran.StdOut;
  AStdErr := Trim(Ran.StdErr);
  Result := Ran.ExitCode;
end;

{ The local path of a file:// repository, read as file:// archives are: percent escapes decoded, a host
  (file://server/share) as a network share. }
function ResolveFileUrlToGitPath(const ANormRepoUrl: string): string;
begin
  Result := ANormRepoUrl;
  if not StartsWithCI(ANormRepoUrl, 'file://') then
    Exit;
  TryResolveLocalFileUrl(ANormRepoUrl, Result);
  if (not DirectoryExists(Result)) and DirectoryExists(Result + '.git') then
    Result := Result + '.git';
end;

function TryInspectViaGitCli(const ANormRepoUrl: string; var AInfo: TGitRepoInspection;
  out AErrMsg: string): Boolean;
var
  Target, OutText, ErrText, Line, LeftPart, RightPart: string;
  Lines: TStringList;
  I, TabPos: Integer;
  Peeled: Boolean;
begin
  Result := False;
  AErrMsg := '';
  Target := ResolveFileUrlToGitPath(ANormRepoUrl);
  try
    if RunGitCapture('', ['ls-remote', '--symref', Target], OutText, ErrText) <> 0 then
    begin
      AErrMsg := ErrText;
      Exit(False);
    end;
  except
    on E: Exception do
    begin
      AErrMsg := E.Message;
      Exit(False);
    end;
  end;

  Lines := TStringList.Create;
  try
    Lines.Text := OutText;
    for I := 0 to Lines.Count - 1 do
    begin
      Line := Trim(Lines[I]);
      if Line = '' then
        Continue;
      TabPos := Pos(#9, Line);
      if TabPos <= 0 then
        TabPos := Pos(' ', Line);
      if TabPos <= 0 then
        Continue;

      LeftPart := Trim(Copy(Line, 1, TabPos - 1));
      RightPart := Trim(Copy(Line, TabPos + 1, MaxInt));

      if StartsWithCI(LeftPart, 'ref: refs/heads/') and (RightPart = 'HEAD') then
      begin
        AInfo.DefaultBranch := Copy(LeftPart, Length('ref: refs/heads/') + 1, MaxInt);
        Continue;
      end;

      if (Length(LeftPart) = 40) and IsHexCommitSpecifier(LeftPart) then
      begin
        Peeled := False;
        if (Length(RightPart) > 3) and (Copy(RightPart, Length(RightPart) - 2, 3) = '^{}') then
        begin
          Peeled := True;
          RightPart := Copy(RightPart, 1, Length(RightPart) - 3);
        end;
        UpsertRemoteRef(AInfo.Refs, LeftPart, RightPart, Peeled);
      end;
    end;
  finally
    Lines.Free;
  end;

  Result := True;
end;

function InspectGitRepository(const ANormRepoUrl: string; Quiet: Boolean): TGitRepoInspection;
var
  SmartBody, FallbackErr, HttpErr: string;
  UsedSmartHttp: Boolean;
begin
  Result := Default(TGitRepoInspection);
  Result.NormalizedUrl := ANormRepoUrl;
  UsedSmartHttp := False;
  HttpErr := '';
  if not Quiet then
    LogPhaseStep(lpResolve, Format('Inspecting %s...', [ANormRepoUrl]));

  if StartsWithCI(ANormRepoUrl, 'https://') or StartsWithCI(ANormRepoUrl, 'http://') then
  begin
    try
      SmartBody := HttpGetText(ANormRepoUrl + '.git/info/refs?service=git-upload-pack');
      UsedSmartHttp := ParseGitSmartHttpRefs(SmartBody, Result);
    except
      on E: Exception do
        HttpErr := E.Message;
    end;

    if not UsedSmartHttp then
    begin
      try
        SmartBody := HttpGetText(ANormRepoUrl + '/info/refs?service=git-upload-pack');
        UsedSmartHttp := ParseGitSmartHttpRefs(SmartBody, Result);
      except
        on E: Exception do
          if HttpErr = '' then
            HttpErr := E.Message;
      end;
    end;
  end;

  if not UsedSmartHttp then
  begin
    if not TryInspectViaGitCli(ANormRepoUrl, Result, FallbackErr) then
    begin
      if HttpErr <> '' then
        raise ENikError.CreateFmt('Failed to query Git repository ''%s'': %s', [ANormRepoUrl, HttpErr])
      else
        raise ENikError.CreateFmt('Failed to query Git repository ''%s'': %s', [ANormRepoUrl, FallbackErr]);
    end;
  end;

  FinalizeRepoInspection(Result);
end;

{$PUSH}
{$WARN SYMBOL_PLATFORM OFF}
function FindCachedGitPackageDir(const ANormRepoUrl, ACommitOrPrefix: string;
  out AResolvedCommit40, ACacheDir, AIntegrity: string): Boolean;
var
  RepoCacheBase, PrefixLower, CandidateDir, MarkerIntegrity: string;
  Rec: TSearchRec;
begin
  // A short pin must name one commit: two cached commits with that prefix are an error, as in git itself
  Result := False;
  AResolvedCommit40 := '';
  ACacheDir := '';
  AIntegrity := '';

  PrefixLower := LowerCase(Trim(ACommitOrPrefix));
  if not IsHexCommitSpecifier(PrefixLower) then
    Exit;

  RepoCacheBase := GetGitRepoCacheBaseDir(ANormRepoUrl);
  if not DirectoryExists(RepoCacheBase) then
    Exit;

  if Length(PrefixLower) = 40 then
  begin
    CandidateDir := JoinPath(RepoCacheBase, PrefixLower);
    MarkerIntegrity := ReadMarkerField(CandidateDir, 'integrity');
    if MarkerIntegrity <> '' then
    begin
      AResolvedCommit40 := PrefixLower;
      ACacheDir := CandidateDir;
      AIntegrity := MarkerIntegrity;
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
                [ACommitOrPrefix, ANormRepoUrl, AResolvedCommit40, LowerCase(Rec.Name)]);
            AResolvedCommit40 := LowerCase(Rec.Name);
            ACacheDir := CandidateDir;
            AIntegrity := MarkerIntegrity;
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

function TryBuildForgeArchiveUrl(const ANormRepoUrl, ACommitOrPrefix: string; out AArchiveUrl: string): Boolean;
var
  SchemeSep, SlashPos: Integer;
  Scheme, Rest, Host, PathPart: string;
begin
  Result := False;
  AArchiveUrl := '';
  SchemeSep := Pos('://', ANormRepoUrl);
  if SchemeSep <= 0 then
    Exit;
  Scheme := LowerCase(Copy(ANormRepoUrl, 1, SchemeSep - 1));
  if (Scheme <> 'https') and (Scheme <> 'http') then
    Exit;

  Rest := Copy(ANormRepoUrl, SchemeSep + 3, MaxInt);
  SlashPos := Pos('/', Rest);
  if SlashPos <= 1 then
    Exit;

  Host := LowerCase(Copy(Rest, 1, SlashPos - 1));
  PathPart := Copy(Rest, SlashPos, MaxInt);

  if Host = 'github.com' then
  begin
    AArchiveUrl := Scheme + '://' + Host + PathPart + '/archive/' + ACommitOrPrefix + '.zip';
    Exit(True);
  end;

  if (Host = 'gitlab.com') or (Pos('gitlab.', Host) > 0) then
  begin
    AArchiveUrl := Scheme + '://' + Host + PathPart + '/-/archive/' + ACommitOrPrefix + '/archive.zip';
    Exit(True);
  end;

  if (Host = 'codeberg.org') or (Pos('gitea.', Host) > 0) or (Pos('forgejo.', Host) > 0) then
  begin
    AArchiveUrl := Scheme + '://' + Host + PathPart + '/archive/' + ACommitOrPrefix + '.zip';
    Exit(True);
  end;
end;

{$PUSH}
{$WARN SYMBOL_PLATFORM OFF}
function InspectSingleTopFolderSuffix40(const AExtractedDir: string): string;
var
  Rec: TSearchRec;
  DashPos: Integer;
  Tail: string;
begin
  Result := '';
  if FindFirst(IncludeTrailingPathDelimiter(AExtractedDir) + AllFilesMask, faDirectory, Rec) = 0 then
  begin
    try
      repeat
        if (Rec.Name = '.') or (Rec.Name = '..') or SameText(Rec.Name, '__MACOSX') then
          Continue;
        if (Rec.Attr and faDirectory) <> 0 then
        begin
          DashPos := LastDelimiter('-', Rec.Name);
          if DashPos > 0 then
          begin
            Tail := Copy(Rec.Name, DashPos + 1, MaxInt);
            if (Length(Tail) = 40) and IsHexCommitSpecifier(Tail) then
              Exit(LowerCase(Tail));
          end;
        end;
      until SysUtils.FindNext(Rec) <> 0;
    finally
      SysUtils.FindClose(Rec);
    end;
  end;
end;
{$POP}

function UnpackForgeArchive(const Archive, CommitOrPrefix, StagingTreeDir: string; Extract: TArchiveExtractor;
  out FullCommit40: string): Boolean;
var
  Detected40: string;
begin
  Result := False;
  FullCommit40 := '';
  // Inspect outer <repo>-<40sha>/ folder before unwrapping so short commit prefixes resolve to 40-char SHA.
  // A body that is no archive (an HTML page of a proxy or captive portal) leaves the git CLI fallback.
  try
    Extract(Archive, StagingTreeDir, False);
  except
    DeleteDirectoryRecursive(StagingTreeDir);
    EnsureDirExists(StagingTreeDir);
    Exit(False);
  end;
  Detected40 := InspectSingleTopFolderSuffix40(StagingTreeDir);
  if (Length(CommitOrPrefix) = 40) and ((Detected40 = '') or SameText(Detected40, CommitOrPrefix)) then
    FullCommit40 := LowerCase(CommitOrPrefix)
  else if (Length(Detected40) = 40) and StartsWithCI(Detected40, CommitOrPrefix) then
    FullCommit40 := Detected40
  else
  begin
    // Cannot confirm full 40-char commit SHA from archive wrapper; let git CLI fallback resolve it
    DeleteDirectoryRecursive(StagingTreeDir);
    EnsureDirExists(StagingTreeDir);
    Exit(False);
  end;

  UnwrapSingleRootDirectory(StagingTreeDir);
  Result := True;
end;

function TryFetchGitViaForgeArchive(const ANormRepoUrl, ACommitOrPrefix, AStagingTreeDir: string;
  out AFullCommit40: string; Quiet: Boolean): Boolean;
var
  ArchiveUrl, TempZipPath: string;
begin
  Result := False;
  AFullCommit40 := '';
  if not TryBuildForgeArchiveUrl(ANormRepoUrl, ACommitOrPrefix, ArchiveUrl) then
    Exit;

  TempZipPath := AStagingTreeDir + '.zip';
  try
    try
      DownloadFileWithLog(ArchiveUrl, TempZipPath, 'Downloading', 0, Quiet);
    except
      if FileExists(TempZipPath) then
        SysUtils.DeleteFile(TempZipPath);
      Exit(False);
    end;

    if not Quiet then
      LogPhaseStep(lpExtract, Format('Extracting %s...', [ANormRepoUrl]));
    Result := UnpackForgeArchive(TempZipPath, ACommitOrPrefix, AStagingTreeDir, @ExtractPackageArchive,
      AFullCommit40);
  finally
    if FileExists(TempZipPath) then
      SysUtils.DeleteFile(TempZipPath);
  end;
end;

// Full commit id of an abbreviated one, looked up among the objects of the clone in AWorkDir. Unlike
// 'git checkout <prefix>' this never picks a branch or tag that happens to be named like the prefix.
function ResolveCommitPrefix(const AWorkDir, ANormRepoUrl, APrefix: string): string;
var
  OutText, ErrText, Candidate, TypeText: string;
  Lines: TStringList;
  I: Integer;
begin
  Result := '';
  if RunGitCapture(AWorkDir, ['rev-parse', '--disambiguate=' + APrefix], OutText, ErrText) <> 0 then
    raise ENikError.CreateFmt('Commit ''%s'' not found in ''%s'': %s', [APrefix, ANormRepoUrl, ErrText]);
  Lines := TStringList.Create;
  try
    Lines.Text := OutText;
    for I := 0 to Lines.Count - 1 do
    begin
      Candidate := LowerCase(Trim(Lines[I]));
      if (Length(Candidate) <> 40) or (not IsHexCommitSpecifier(Candidate)) then
        Continue;
      if (RunGitCapture(AWorkDir, ['cat-file', '-t', Candidate], TypeText, ErrText) <> 0) or
         (Trim(TypeText) <> 'commit') then
        Continue;
      if Result <> '' then
        raise ENikError.CreateFmt('Commit ''%s'' is ambiguous in ''%s'' (%s, %s, ...); pin more digits.',
          [APrefix, ANormRepoUrl, Result, Candidate]);
      Result := Candidate;
    end;
  finally
    Lines.Free;
  end;
  if Result = '' then
    raise ENikError.CreateFmt('Commit ''%s'' not found in ''%s''.', [APrefix, ANormRepoUrl]);
end;

procedure FetchGitViaCli(const ANormRepoUrl, ACommitOrPrefix, AStagingTreeDir: string;
  out AFullCommit40: string);
var
  Target, OutText, ErrText, Commit: string;
  FetchOk: Boolean;
begin
  Target := ResolveFileUrlToGitPath(ANormRepoUrl);
  FetchOk := False;

  // A shallow fetch needs the full id: an abbreviated one would be taken as a branch or tag name.
  if Length(ACommitOrPrefix) = 40 then
    if RunGitCapture(AStagingTreeDir, ['init', '-q'], OutText, ErrText) = 0 then
    begin
      if RunGitCapture(AStagingTreeDir, ['remote', 'add', 'origin', Target], OutText, ErrText) = 0 then
      begin
        if RunGitCapture(AStagingTreeDir, ['fetch', '--depth', '1', 'origin', ACommitOrPrefix], OutText, ErrText) = 0 then
        begin
          if RunGitCapture(AStagingTreeDir, ['checkout', '-q', '--detach', 'FETCH_HEAD'], OutText, ErrText) = 0 then
            FetchOk := True;
        end;
      end;
    end;

  if not FetchOk then
  begin
    DeleteDirectoryRecursive(AStagingTreeDir);
    EnsureDirExists(AStagingTreeDir);
    if RunGitCapture('', ['clone', '-q', '--no-checkout', Target, AStagingTreeDir], OutText, ErrText) <> 0 then
      raise ENikError.CreateFmt('Failed to clone Git dependency ''%s'': %s', [ANormRepoUrl, ErrText]);
    if Length(ACommitOrPrefix) = 40 then
      Commit := LowerCase(ACommitOrPrefix)
    else
      Commit := ResolveCommitPrefix(AStagingTreeDir, ANormRepoUrl, LowerCase(ACommitOrPrefix));
    if RunGitCapture(AStagingTreeDir, ['checkout', '-q', '--detach', Commit], OutText, ErrText) <> 0 then
      raise ENikError.CreateFmt('Commit ''%s'' not found in ''%s'': %s', [ACommitOrPrefix, ANormRepoUrl, ErrText]);
  end;

  if RunGitCapture(AStagingTreeDir, ['rev-parse', 'HEAD'], OutText, ErrText) <> 0 then
    raise ENikError.CreateFmt('Failed to resolve HEAD commit for ''%s'': %s', [ANormRepoUrl, ErrText]);

  AFullCommit40 := LowerCase(Trim(OutText));
  if (Length(AFullCommit40) <> 40) or (not IsHexCommitSpecifier(AFullCommit40)) then
    raise ENikError.CreateFmt('Unexpected commit hash ''%s'' resolved from ''%s''.', [AFullCommit40, ANormRepoUrl]);
  if not StartsWithCI(AFullCommit40, ACommitOrPrefix) then
    raise ENikError.CreateFmt('Commit ''%s'' of ''%s'' resolved to %s, which does not match the pin.',
      [ACommitOrPrefix, ANormRepoUrl, AFullCommit40]);

  DeleteDirectoryRecursive(JoinPath(AStagingTreeDir, '.git'));
end;

const
  // Moving a staged entry in takes a moment; a process that waits longer is stuck.
  PublishLockTimeoutMs = 60000;

procedure PublishCacheEntry(const StagingDir, FinalDir, Expected: string; IsComplete: TCacheEntryCheck);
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

function GitCacheEntryIsComplete(const Dir, Expected: string): Boolean;
begin
  Result := ReadMarkerField(Dir, 'integrity') <> '';
end;

function ArchiveCacheEntryIsComplete(const Dir, Expected: string): Boolean;
begin
  Result := SameText(ReadMarkerField(Dir, 'sha256'), Expected);
end;

procedure EnsureGitPackageCached(const ANormRepoUrl, ACommitOrPrefix, AExpectedIntegrity: string;
  out AResolvedCommit40, ACacheDir, AActualIntegrity: string; Quiet, Rehash: Boolean);
var
  StagingDir, FinalDir: string;
begin
  // Last line of defence before the value is handed to git or used as a cache directory name.
  if not IsHexCommitSpecifier(ACommitOrPrefix) then
    raise ENikError.CreateFmt('Invalid commit ''%s'' for Git dependency ''%s'' (expected 7 to 40 hexadecimal digits).',
      [ACommitOrPrefix, ANormRepoUrl]);

  if FindCachedGitPackageDir(ANormRepoUrl, ACommitOrPrefix, AResolvedCommit40, ACacheDir, AActualIntegrity) then
  begin
    if Rehash then
      AActualIntegrity := ComputeDirectoryTreeIntegrity(ACacheDir);
    if (AExpectedIntegrity <> '') and (not SameText(AActualIntegrity, AExpectedIntegrity)) then
      raise ENikError.CreateFmt(
        'Package integrity mismatch for ''%s'' (%s): nik.lock expects %s, but cached tree computed %s.',
        [ANormRepoUrl, AResolvedCommit40, AExpectedIntegrity, AActualIntegrity]);
    Exit;
  end;

  if not Quiet then
    LogPhaseStep(lpFetch, Format('Fetching %s (%s)...', [ANormRepoUrl, Copy(ACommitOrPrefix, 1, 8)]));

  StagingDir := NextStagingDir('git');
  try
    if not TryFetchGitViaForgeArchive(ANormRepoUrl, ACommitOrPrefix, StagingDir, AResolvedCommit40, Quiet) then
      FetchGitViaCli(ANormRepoUrl, ACommitOrPrefix, StagingDir, AResolvedCommit40);

    AActualIntegrity := ComputeDirectoryTreeIntegrity(StagingDir);
    if (AExpectedIntegrity <> '') and (not SameText(AActualIntegrity, AExpectedIntegrity)) then
      raise ENikError.CreateFmt(
        'Package integrity mismatch for ''%s'' (%s): nik.lock expects %s, but fetched tree computed %s.',
        [ANormRepoUrl, AResolvedCommit40, AExpectedIntegrity, AActualIntegrity]);

    WriteMarkerFile(StagingDir, AActualIntegrity, '');

    FinalDir := JoinPath(GetGitRepoCacheBaseDir(ANormRepoUrl), AResolvedCommit40);
    PublishCacheEntry(StagingDir, FinalDir, '', @GitCacheEntryIsComplete);
    ACacheDir := FinalDir;
  finally
    if DirectoryExists(StagingDir) then
      DeleteDirectoryRecursive(StagingDir);
  end;
end;

function FindCachedArchiveDir(const AExpectedSha256: string; out ACacheDir: string): Boolean;
var
  NormHex, CandidateDir: string;
begin
  Result := False;
  ACacheDir := '';
  if not ValidateHexSha256(AExpectedSha256, NormHex) then
    Exit;

  CandidateDir := JoinPath(JoinPath(GetNikrunPkgCacheDir, 'archive'), NormHex);
  if SameText(ReadMarkerField(CandidateDir, 'sha256'), NormHex) then
  begin
    ACacheDir := CandidateDir;
    Result := True;
  end;
end;

procedure EnsureArchivePackageCached(const ASourceUrlOrLocalPath: string; AIsLocalFile: Boolean;
  const AExpectedSha256: string; out AActualSha256, ACacheDir: string; Quiet: Boolean);
begin
  CacheArchivePackage(ASourceUrlOrLocalPath, AIsLocalFile, AExpectedSha256, @ExtractPackageArchive,
    AActualSha256, ACacheDir, Quiet);
end;

procedure CacheArchivePackage(const Source: string; IsLocalFile: Boolean; const ExpectedSha256: string;
  Extract: TArchiveExtractor; out ActualSha256, CacheDir: string; Quiet: Boolean);
var
  StagingRoot, ArchiveFile, ExtractDir, FinalDir, Ext: string;

  procedure CheckExpectedSha256;
  begin
    if (ExpectedSha256 <> '') and (not SameText(ActualSha256, ExpectedSha256)) then
      raise ENikError.CreateFmt('Archive SHA-256 mismatch for ''%s'': expected %s, got %s.',
        [Source, LowerCase(ExpectedSha256), ActualSha256]);
  end;

begin
  // Fast cache hit for remote archives when SHA-256 is already pinned in nik.lock / nik.yaml
  if (not IsLocalFile) and (ExpectedSha256 <> '') and FindCachedArchiveDir(ExpectedSha256, CacheDir) then
  begin
    ActualSha256 := LowerCase(ExpectedSha256);
    Exit;
  end;

  if IsLocalFile then
  begin
    if not FileExists(Source) then
      raise ENikError.CreateFmt('Local dependency archive not found: %s', [Source]);
    ActualSha256 := LowerCase(Sha256FileHex(Source));
    CheckExpectedSha256;
    if FindCachedArchiveDir(ActualSha256, CacheDir) then
      Exit;
  end;

  StagingRoot := NextStagingDir('archive');
  try
    if IsLocalFile then
    begin
      // The file may change between its hash and the unpacking: unpack a copy and hash that one
      ArchiveFile := JoinPath(StagingRoot, ExtractFileName(Source));
      CopyFileBinary(Source, ArchiveFile);
    end
    else
    begin
      Ext := GetSupportedArchiveExt(Source);
      if Ext = '' then
        Ext := '.zip';
      ArchiveFile := JoinPath(StagingRoot, 'download' + Ext);
      if not Quiet then
        LogPhaseStep(lpDownload, Format('Downloading %s...', [Source]));
      DownloadFileWithLog(Source, ArchiveFile, 'Downloading', 0, Quiet);
      if not Quiet then
        LogPhaseStep(lpVerify, 'Verifying archive SHA-256...');
    end;
    ActualSha256 := LowerCase(Sha256FileHex(ArchiveFile));
    CheckExpectedSha256;
    if FindCachedArchiveDir(ActualSha256, CacheDir) then
      Exit;

    ExtractDir := JoinPath(StagingRoot, 'extracted');
    EnsureDirExists(ExtractDir);
    if not Quiet then
      LogPhaseStep(lpExtract, 'Extracting package archive...');
    Extract(ArchiveFile, ExtractDir, True);
    WriteMarkerFile(ExtractDir, '', ActualSha256);

    FinalDir := JoinPath(JoinPath(GetNikrunPkgCacheDir, 'archive'), ActualSha256);
    PublishCacheEntry(ExtractDir, FinalDir, ActualSha256, @ArchiveCacheEntryIsComplete);
    CacheDir := FinalDir;
  finally
    if DirectoryExists(StagingRoot) then
      DeleteDirectoryRecursive(StagingRoot);
  end;
end;

end.
