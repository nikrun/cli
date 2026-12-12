unit nik.git.host;

{$mode objfpc}{$H+}

{ Abstraction for Git hosting platforms (forges) and their non-Git HTTP archive conventions,
  independent of caching and dependency resolution. Concrete hosts (GitHub, GitLab, Gitea/Forgejo)
  register their class via RegisterGitHost so TGitRepository can download commit archives without
  depending on individual host units. }

interface

uses
  SysUtils, nik.archive;

type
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
  end;

  TGitHostClass = class of TGitHost;

procedure RegisterGitHost(HostClass: TGitHostClass);
function FindGitHostForUrl(const NormRepoUrl: string; out HostClass: TGitHostClass;
  out Scheme, Host, PathPart: string): Boolean;
function TryBuildGitHostArchiveUrl(const NormRepoUrl, CommitOrPrefix: string;
  out ArchiveUrl: string; out HostClass: TGitHostClass): Boolean;

implementation

uses
  nik.fs;

var
  GRegisteredHosts: array of TGitHostClass = nil;

function StartsWithCI(const Text, Prefix: string): Boolean;
begin
  Result := (Length(Text) >= Length(Prefix)) and
            SameText(Copy(Text, 1, Length(Prefix)), Prefix);
end;

function IsHex40(const S: string): Boolean;
var
  I: Integer;
  Ch: Char;
begin
  if Length(S) <> 40 then
    Exit(False);
  for I := 1 to 40 do
  begin
    Ch := S[I];
    if not (((Ch >= '0') and (Ch <= '9')) or
            ((Ch >= 'a') and (Ch <= 'f')) or
            ((Ch >= 'A') and (Ch <= 'F'))) then
      Exit(False);
  end;
  Result := True;
end;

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

function FindGitHostForUrl(const NormRepoUrl: string; out HostClass: TGitHostClass;
  out Scheme, Host, PathPart: string): Boolean;
var
  SchemeSep, SlashPos, I: Integer;
  Rest: string;
begin
  Result := False;
  HostClass := nil;
  Scheme := '';
  Host := '';
  PathPart := '';

  SchemeSep := Pos('://', NormRepoUrl);
  if SchemeSep <= 0 then
    Exit;
  Scheme := LowerCase(Copy(NormRepoUrl, 1, SchemeSep - 1));
  if (Scheme <> 'https') and (Scheme <> 'http') then
    Exit;

  Rest := Copy(NormRepoUrl, SchemeSep + 3, MaxInt);
  SlashPos := Pos('/', Rest);
  if SlashPos <= 1 then
    Exit;

  Host := LowerCase(Copy(Rest, 1, SlashPos - 1));
  PathPart := Copy(Rest, SlashPos, MaxInt);

  for I := 0 to High(GRegisteredHosts) do
    if GRegisteredHosts[I].MatchesHost(Host) then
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
            if IsHex40(Tail) then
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

end.
