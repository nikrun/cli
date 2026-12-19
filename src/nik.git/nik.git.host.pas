unit nik.git.host;

{ Abstraction for Git hosting platforms (forges) and their non-Git HTTP archive conventions,
  independent of caching and dependency resolution. Concrete hosts (GitHub, GitLab, Gitea/Forgejo)
  register their class via RegisterGitHost so TGitRepository can download commit archives without
  depending on individual host units. }

interface

uses
  SysUtils, nik.archive, nik.types;

type
  { Outcome of TGitHost.TryParseWebUrl: the path is no web URL of this host (WebUrlNone), a file or
    directory URL of it (WebUrlMatch), or malformed for this host (WebUrlInvalid). }
  TWebUrlMatch = (WebUrlNone, WebUrlMatch, WebUrlInvalid);

  { Represents a Git hosting platform's non-Git HTTP conventions (host matching, commit archive URL
    layout, and unpacking of host-served commit archives). Concrete subclasses are stateless metaclasses
    (class of TGitHost) registered via RegisterGitHost. }
  TGitHost = class
  public
    class function Name: string; virtual; abstract;
    { Whether Host (lowercase hostname without scheme or path) belongs to this Git host. }
    class function MatchesHost(const Host: string): Boolean; virtual; abstract;
    { Builds the HTTP(S) commit archive URL for Scheme://Host + PathPart (PathPart starts with '/'). }
    class function BuildArchiveUrl(const Scheme, Host, PathPart, CommitOrPrefix: string): string;
      virtual; abstract;
    { Unpacks a host-served commit archive (typically one folder <repo>-<40 hex digits>) into
      StagingTreeDir without that outer folder. Returns False (with StagingTreeDir left empty)
      when Archive is not a valid archive or its folder cannot confirm CommitOrPrefix. }
    class function UnpackCommitArchive(const Archive, CommitOrPrefix, StagingTreeDir: string;
      Extract: TArchiveExtractor; out FullCommit40: string): Boolean; virtual;
    { Recognizes a web URL of a file or directory in a repository ('.../blob/<ref>/<path>', raw URLs).
      Host is the lowercase hostname, Segs the non-empty path segments. On WebUrlMatch, RepoHost is the
      host of the repository when it differs from Host (else ''), RepoPath the '<owner>/<repo>' path,
      RefAndPath the still ambiguous '<ref>/<path>', and IsTree whether it addresses a directory. On
      WebUrlInvalid, ErrMsg says what the URL has to look like. The default matches nothing. }
    class function TryParseWebUrl(const Host: string; const Segs: TStringArray;
      out RepoHost, RepoPath, RefAndPath: string; out IsTree: Boolean;
      out ErrMsg: string): TWebUrlMatch; virtual;
  end;

  TGitHostClass = class of TGitHost;

procedure RegisterGitHost(HostClass: TGitHostClass);
{ Whether the first label of Host is Wanted: 'gitlab.acme.internal' starts with 'gitlab',
  'mygitlab.example' and 'docs.gitlab.example' do not. }
function HostStartsWithLabel(const Host, Wanted: string): Boolean;
{ Asks every registered host in turn whether Segs of a URL on Host is one of its file or directory URLs. }
function TryParseGitHostWebUrl(const Host: string; const Segs: TStringArray;
  out RepoHost, RepoPath, RefAndPath: string; out IsTree: Boolean;
  out ErrMsg: string): TWebUrlMatch;
{ Path segments of a URL path without empty ones, and the segments First..Last joined with '/'. }
function SplitPathSegments(const Path: string): TStringArray;
function JoinPathSegments(const Segs: TStringArray; First, Last: Integer): string;
function FindGitHostForUrl(const NormRepoUrl: string; out HostClass: TGitHostClass;
  out Scheme, Host, PathPart: string): Boolean;
function TryBuildGitHostArchiveUrl(const NormRepoUrl, CommitOrPrefix: string;
  out ArchiveUrl: string; out HostClass: TGitHostClass): Boolean;

implementation

uses
  nik.git, nik.fs, nik.url;

var
  GRegisteredHosts: array of TGitHostClass = nil;

procedure RegisterGitHost(HostClass: TGitHostClass);
var
  I, N: Integer;
begin
  if HostClass = nil then
    Exit;
  for I := 0 to High(GRegisteredHosts) do
    if GRegisteredHosts[I] = HostClass then
      Exit;
  N := Length(GRegisteredHosts);
  SetLength(GRegisteredHosts, N + 1);
  GRegisteredHosts[N] := HostClass;
end;

function HostStartsWithLabel(const Host, Wanted: string): Boolean;
begin
  Result := SameText(Copy(Host, 1, Length(Wanted) + 1), Wanted + '.');
end;

function TryParseGitHostWebUrl(const Host: string; const Segs: TStringArray;
  out RepoHost, RepoPath, RefAndPath: string; out IsTree: Boolean;
  out ErrMsg: string): TWebUrlMatch;
var
  I: Integer;
begin
  Result := WebUrlNone;
  RepoHost := '';
  RepoPath := '';
  RefAndPath := '';
  IsTree := False;
  ErrMsg := '';
  for I := 0 to High(GRegisteredHosts) do
  begin
    Result := GRegisteredHosts[I].TryParseWebUrl(Host, Segs, RepoHost, RepoPath, RefAndPath, IsTree, ErrMsg);
    if Result <> WebUrlNone then
      Exit;
  end;
end;

function SplitPathSegments(const Path: string): TStringArray;
var
  Start, I, N: Integer;
  Seg: string;
begin
  Result := nil;
  Start := 1;
  for I := 1 to Length(Path) + 1 do
    if (I > Length(Path)) or (Path[I] = '/') then
    begin
      Seg := Copy(Path, Start, I - Start);
      Start := I + 1;
      if Seg = '' then
        Continue;
      N := Length(Result);
      SetLength(Result, N + 1);
      Result[N] := Seg;
    end;
end;

function JoinPathSegments(const Segs: TStringArray; First, Last: Integer): string;
var
  I: Integer;
begin
  Result := '';
  for I := First to Last do
  begin
    if Result <> '' then
      Result := Result + '/';
    Result := Result + Segs[I];
  end;
end;

function FindGitHostForUrl(const NormRepoUrl: string; out HostClass: TGitHostClass;
  out Scheme, Host, PathPart: string): Boolean;
var
  Parts: TUrlParts;
  I: Integer;
begin
  Result := False;
  HostClass := nil;
  Scheme := '';
  Host := '';
  PathPart := '';
  if (not TryParseUrl(NormRepoUrl, Parts)) or ((Parts.Scheme <> 'https') and (Parts.Scheme <> 'http')) or
     (Parts.Host = '') or (Parts.Path = '') then
    Exit;
  Scheme := Parts.Scheme;
  Host := Parts.HostAndPort;
  PathPart := Parts.Path;

  for I := 0 to High(GRegisteredHosts) do
    if GRegisteredHosts[I].MatchesHost(Parts.Host) then
    begin
      HostClass := GRegisteredHosts[I];
      Exit(True);
    end;
end;

function TryBuildGitHostArchiveUrl(const NormRepoUrl, CommitOrPrefix: string;
  out ArchiveUrl: string; out HostClass: TGitHostClass): Boolean;
var
  Scheme, Host, PathPart: string;
begin
  ArchiveUrl := '';
  Result := FindGitHostForUrl(NormRepoUrl, HostClass, Scheme, Host, PathPart);
  if Result then
    ArchiveUrl := HostClass.BuildArchiveUrl(Scheme, Host, PathPart, CommitOrPrefix);
end;

{$PUSH}
{$WARN SYMBOL_PLATFORM OFF}
function InspectSingleTopFolderSuffix40(const ExtractedDir: string): string;
var
  Rec: TSearchRec;
  DashPos: Integer;
  Tail: string;
begin
  Result := '';
  if FindFirst(IncludeTrailingPathDelimiter(ExtractedDir) + AllFilesMask, faDirectory, Rec) = 0 then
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
            if IsFullHexCommit(Tail) then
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

{ TGitHost }

class function TGitHost.TryParseWebUrl(const Host: string; const Segs: TStringArray;
  out RepoHost, RepoPath, RefAndPath: string; out IsTree: Boolean; out ErrMsg: string): TWebUrlMatch;
begin
  RepoHost := '';
  RepoPath := '';
  RefAndPath := '';
  IsTree := False;
  ErrMsg := '';
  Result := WebUrlNone;
end;

class function TGitHost.UnpackCommitArchive(const Archive, CommitOrPrefix, StagingTreeDir: string;
  Extract: TArchiveExtractor; out FullCommit40: string): Boolean;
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
  else if (Length(Detected40) = 40) and StartsWithIgnoreCase(Detected40, CommitOrPrefix) then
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

end.
