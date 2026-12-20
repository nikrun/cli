unit nik.git.repository;

{ Protocol and transport facade for any Git repository URL (HTTP/HTTPS, SSH, or file://),
  independent of caching, nik.yaml, and dependency resolution. Owns the repository inspection types
  as well as Smart-HTTP and git ls-remote ref discovery. }

interface

uses
  SysUtils, nik.archive;

type
  { Single advertised Git ref (tag, branch, or HEAD) with its resolved 40-char commit SHA and
    stripped short name (without 'refs/tags/' or 'refs/heads/'). }
  TGitRemoteRef = record
    RefName: string;
    ShortName: string;
    CommitSha: string;
    IsTag: Boolean;
    IsBranch: Boolean;
  end;
  TGitRemoteRefArray = array of TGitRemoteRef;

  { Snapshot of a remote Git repository's advertised refs returned by TGitRepository.Inspect,
    including HEAD, default branch, and all refs. }
  TGitRepoInspection = record
    NormalizedUrl: string;
    HeadCommit: string;
    DefaultBranch: string;
    Refs: TGitRemoteRefArray;
    { Records or updates an advertised ref, preferring peeled commit SHAs for annotated tags. }
    procedure UpsertRef(const Sha, RefName: string; Peeled: Boolean);
    { Derives HeadCommit (via HEAD or DefaultBranch) once all refs are loaded. }
    procedure Finalize;
    { The commit of the branch Name; False when the repository has no such branch. }
    function FindBranch(const Name: string; out Commit: string): Boolean;
    { The commit of the tag Name; False when the repository has no such tag. }
    function FindTag(const Name: string; out Commit: string): Boolean;
  end;

  { Represents a single Git repository at NormRepoUrl. Inspects its advertised refs (Smart-HTTP first,
    git ls-remote fallback) and checks out a commit tree into a destination directory (trying a
    matching TGitHost archive download as a fast path before falling back to the git CLI). }
  TGitRepository = class
  private
    FNormRepoUrl: string;
    FQuiet: Boolean;
    FExtractor: TArchiveExtractor;
    function TryInspectViaCli(var Info: TGitRepoInspection; out ErrMsg: string): Boolean;
    function TryFetchViaHostArchive(const CommitOrPrefix, DestDir: string; out FullCommit40: string): Boolean;
  public
    constructor Create(const RepoUrl: string; IsQuiet: Boolean = True; ExtractProc: TArchiveExtractor = nil);
    property NormRepoUrl: string read FNormRepoUrl;
    property Quiet: Boolean read FQuiet;

    function Inspect: TGitRepoInspection;
    procedure CheckoutCommit(const CommitOrPrefix, DestDir: string; out FullCommit40: string);
  end;

implementation

uses
  Classes, nik.types, nik.fs, nik.http, nik.download, nik.log,
  nik.process.runner, nik.process.git,
  nik.git, nik.git.host, nik.git.host.github, nik.git.host.gitlab, nik.git.host.gitea,
  nik.git.repository.cli;

{ TGitRepoInspection }

procedure TGitRepoInspection.UpsertRef(const Sha, RefName: string; Peeled: Boolean);
var
  I, N: Integer;
  CleanRef, ShortStr: string;
  TagFlag, BranchFlag: Boolean;
begin
  if Length(Sha) <> 40 then
    Exit;

  CleanRef := Trim(RefName);
  if Peeled then
  begin
    for I := 0 to High(Refs) do
      if Refs[I].RefName = CleanRef then
      begin
        Refs[I].CommitSha := LowerCase(Sha);
        Exit;
      end;
  end;

  for I := 0 to High(Refs) do
    if Refs[I].RefName = CleanRef then
      Exit;

  TagFlag := StartsWithIgnoreCase(CleanRef, 'refs/tags/');
  BranchFlag := StartsWithIgnoreCase(CleanRef, 'refs/heads/');
  if TagFlag then
    ShortStr := Copy(CleanRef, Length('refs/tags/') + 1, MaxInt)
  else if BranchFlag then
    ShortStr := Copy(CleanRef, Length('refs/heads/') + 1, MaxInt)
  else
    ShortStr := CleanRef;

  N := Length(Refs);
  SetLength(Refs, N + 1);
  Refs[N] := Default(TGitRemoteRef);
  Refs[N].RefName := CleanRef;
  Refs[N].ShortName := ShortStr;
  Refs[N].CommitSha := LowerCase(Sha);
  Refs[N].IsTag := TagFlag;
  Refs[N].IsBranch := BranchFlag;
end;

function TGitRepoInspection.FindBranch(const Name: string; out Commit: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(Refs) do
    if Refs[I].IsBranch and (Refs[I].ShortName = Name) then
    begin
      Commit := Refs[I].CommitSha;
      Exit(True);
    end;
  Commit := '';
  Result := False;
end;

function TGitRepoInspection.FindTag(const Name: string; out Commit: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(Refs) do
    if Refs[I].IsTag and (Refs[I].ShortName = Name) then
    begin
      Commit := Refs[I].CommitSha;
      Exit(True);
    end;
  Commit := '';
  Result := False;
end;

procedure TGitRepoInspection.Finalize;
var
  I: Integer;
begin
  for I := 0 to High(Refs) do
    if Refs[I].RefName = 'HEAD' then
    begin
      HeadCommit := Refs[I].CommitSha;
      Break;
    end;

  if (DefaultBranch <> '') and (HeadCommit = '') then
  begin
    for I := 0 to High(Refs) do
      if Refs[I].IsBranch and (Refs[I].ShortName = DefaultBranch) then
      begin
        HeadCommit := Refs[I].CommitSha;
        Break;
      end;
  end;
end;

procedure ExtractSymrefDefaultBranch(const Caps: string; var DefaultBranch: string);
const
  KEY = 'symref=HEAD:refs/heads/';
var
  P, EndPos: Integer;
  Sub: string;
begin
  P := Pos(KEY, Caps);
  if P <= 0 then
    Exit;
  Sub := Copy(Caps, P + Length(KEY), MaxInt);
  EndPos := 1;
  while (EndPos <= Length(Sub)) and (Sub[EndPos] <> ' ') and (Sub[EndPos] <> #9) and
        (Sub[EndPos] <> #10) and (Sub[EndPos] <> #13) and (Sub[EndPos] <> #0) do
    Inc(EndPos);
  DefaultBranch := Copy(Sub, 1, EndPos - 1);
end;

{ Reads the ref advertisement of a smart HTTP server into Info. Only a complete answer counts: the service
  line, its flush, the refs and a closing flush that ends the body. Anything else (an answer that breaks off,
  a lone flush from a proxy) returns False and leaves Info as it was, so no half-read ref stays behind. }
function ParseGitSmartHttpRefs(const Body: string; var Info: TGitRepoInspection): Boolean;
var
  PosIdx, BodyLen, PktLen, Code, SpacePos, NulPos, Flushes: Integer;
  HexLen, Payload, ShaStr, Rest, RefPart, CapsPart: string;
  SawService, Peeled: Boolean;
  Parsed: TGitRepoInspection;
begin
  Result := False;
  Parsed := Info;
  SawService := False;
  Flushes := 0;
  BodyLen := Length(Body);
  PosIdx := 1;

  while PosIdx + 3 <= BodyLen do
  begin
    HexLen := Copy(Body, PosIdx, 4);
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

    Payload := Copy(Body, PosIdx + 4, PktLen - 4);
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

    Parsed.UpsertRef(ShaStr, RefPart, Peeled);
  end;

  // Complete: the refs closed with a flush, and nothing (not even a broken length) after it
  if (Flushes <> 2) or (PosIdx <> BodyLen + 1) then
    Exit(False);
  Info := Parsed;
  Result := True;
end;

function TryInspectGitSmartHttp(const NormRepoUrl: string; var Info: TGitRepoInspection;
  out HttpErr: string): Boolean;
var
  SmartBody: string;
begin
  Result := False;
  HttpErr := '';
  if not (StartsWithIgnoreCase(NormRepoUrl, 'https://') or StartsWithIgnoreCase(NormRepoUrl, 'http://')) then
    Exit;

  try
    SmartBody := HttpGetText(NormRepoUrl + '.git/info/refs?service=git-upload-pack');
    Result := ParseGitSmartHttpRefs(SmartBody, Info);
  except
    on E: Exception do
      HttpErr := E.Message;
  end;

  if not Result then
  begin
    try
      SmartBody := HttpGetText(NormRepoUrl + '/info/refs?service=git-upload-pack');
      Result := ParseGitSmartHttpRefs(SmartBody, Info);
    except
      on E: Exception do
        if HttpErr = '' then
          HttpErr := E.Message;
    end;
  end;
end;

{ TGitRepository }

constructor TGitRepository.Create(const RepoUrl: string; IsQuiet: Boolean;
  ExtractProc: TArchiveExtractor);
begin
  inherited Create;
  FNormRepoUrl := RepoUrl;
  FQuiet := IsQuiet;
  if ExtractProc <> nil then
    FExtractor := ExtractProc
  else
    FExtractor := @ExtractPackageArchive;
end;

function TGitRepository.TryInspectViaCli(var Info: TGitRepoInspection; out ErrMsg: string): Boolean;
var
  Git: TGitClient;
  Ran: TProcessOutput;
  Target, Line, LeftPart, RightPart: string;
  Lines: TStringList;
  I, TabPos: Integer;
  Peeled: Boolean;
begin
  Result := False;
  ErrMsg := '';
  Target := ResolveFileUrlToGitPath(FNormRepoUrl);
  Git := TGitClient.Create;
  try
    try
      Ran := Git.LsRemote(Target, True);
      if Ran.ExitCode <> 0 then
      begin
        ErrMsg := Ran.StdErr;
        Exit(False);
      end;
    except
      on E: Exception do
      begin
        ErrMsg := E.Message;
        Exit(False);
      end;
    end;
  finally
    Git.Free;
  end;

  Lines := TStringList.Create;
  try
    Lines.Text := Ran.StdOut;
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

      if StartsWithIgnoreCase(LeftPart, 'ref: refs/heads/') and (RightPart = 'HEAD') then
      begin
        Info.DefaultBranch := Copy(LeftPart, Length('ref: refs/heads/') + 1, MaxInt);
        Continue;
      end;

      if IsFullHexCommit(LeftPart) then
      begin
        Peeled := False;
        if (Length(RightPart) > 3) and (Copy(RightPart, Length(RightPart) - 2, 3) = '^{}') then
        begin
          Peeled := True;
          RightPart := Copy(RightPart, 1, Length(RightPart) - 3);
        end;
        Info.UpsertRef(LeftPart, RightPart, Peeled);
      end;
    end;
  finally
    Lines.Free;
  end;

  Result := True;
end;

function TGitRepository.Inspect: TGitRepoInspection;
var
  FallbackErr, HttpErr: string;
  UsedSmartHttp: Boolean;
begin
  Result := Default(TGitRepoInspection);
  Result.NormalizedUrl := FNormRepoUrl;
  if not FQuiet then
    LogPhaseStep(lpResolve, Format('Inspecting `%s`...', [FNormRepoUrl]));

  UsedSmartHttp := TryInspectGitSmartHttp(FNormRepoUrl, Result, HttpErr);
  if not UsedSmartHttp then
  begin
    if not TryInspectViaCli(Result, FallbackErr) then
    begin
      if HttpErr <> '' then
        raise ENikError.CreateFmt('Failed to query Git repository `%s`: %s', [FNormRepoUrl, HttpErr])
      else
        raise ENikError.CreateFmt('Failed to query Git repository `%s`: %s', [FNormRepoUrl, FallbackErr]);
    end;
  end;

  Result.Finalize;
end;

function TGitRepository.TryFetchViaHostArchive(const CommitOrPrefix, DestDir: string;
  out FullCommit40: string): Boolean;
var
  ArchiveUrl, TempZipPath: string;
  HostClass: TGitHostClass;
begin
  Result := False;
  FullCommit40 := '';
  if not TryBuildGitHostArchiveUrl(FNormRepoUrl, CommitOrPrefix, ArchiveUrl, HostClass) then
    Exit;

  TempZipPath := DestDir + '.zip';
  try
    try
      DownloadFileWithLog(ArchiveUrl, TempZipPath, 'Downloading', 0, FQuiet);
    except
      if FileExists(TempZipPath) then
        SysUtils.DeleteFile(TempZipPath);
      Exit(False);
    end;

    if not FQuiet then
      LogPhaseStep(lpExtract, Format('Extracting `%s`...', [FNormRepoUrl]));
    Result := HostClass.UnpackCommitArchive(TempZipPath, CommitOrPrefix, DestDir, FExtractor,
      FullCommit40);
  finally
    if FileExists(TempZipPath) then
      SysUtils.DeleteFile(TempZipPath);
  end;
end;

procedure TGitRepository.CheckoutCommit(const CommitOrPrefix, DestDir: string; out FullCommit40: string);
begin
  if not TryFetchViaHostArchive(CommitOrPrefix, DestDir, FullCommit40) then
    FetchGitViaCli(FNormRepoUrl, CommitOrPrefix, DestDir, FExtractor, FullCommit40);
end;

end.
