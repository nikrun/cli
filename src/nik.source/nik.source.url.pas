unit nik.source.url;

{ Pure (network-free) parsing of web source URLs accepted by 'nik run' / 'nik build':
    https://github.com/owner/repo                      repository (default branch)
    https://github.com/owner/repo@v1.2.0               repository pinned to a tag, branch or commit
    https://github.com/owner/repo/blob/main/src/x.pas  file inside a repository
    https://github.com/owner/repo/tree/main/tools      directory inside a repository
    https://raw.githubusercontent.com/owner/repo/main/x.pas
    https://gitlab.com/group/sub/repo/-/blob/main/x.pas
    https://codeberg.org/owner/repo/src/branch/main/x.pas
  The URL forms of file and directory pages belong to the Git hosts (nik.git.host.*), which recognize
  them by hostname; on an unknown host only plain repository URLs are accepted.
  The Git ref and the path of a 'blob' / 'tree' URL are ambiguous ('feature/x/file.pas'), so they are
  kept together in RefAndPath and split later against the refs the remote actually advertises. }

interface

uses
  SysUtils, nik.types;

type
  TSourceUrlParts = record
    RepoUrl: string;      // normalized https repository URL without '.git'
    RefAndPath: string;   // '<ref>/<path>' of a blob/tree/raw URL; '' for plain repository URLs
    IsTree: Boolean;      // RefAndPath addresses a directory
    ExplicitRef: string;  // '@<ref>' suffix of a plain repository URL; '' otherwise
  end;

function TryParseSourceUrl(const ARaw: string; out AParts: TSourceUrlParts;
  out AErrMsg: string): Boolean;

{ Splits '<ref>/<path>' using the longest prefix that is a known ref name (or a hex commit id).
  When ARequirePath is set the path must not be empty. }
function TrySplitRefAndPath(const ARefAndPath: string; const ARefNames: array of string;
  ARequirePath: Boolean; out ARef, APath: string): Boolean;


implementation

uses
  nik.git, nik.git.host, nik.git.host.github, nik.git.host.gitlab, nik.git.host.gitea, nik.manifest.dependency,
  nik.url;

function TryParseSourceUrl(const ARaw: string; out AParts: TSourceUrlParts;
  out AErrMsg: string): Boolean;
var
  S, Host, PathPart, RepoHost, RepoPath, HostErr: string;
  P, AtPos: Integer;
  IsTree: Boolean;
  Segs: TStringArray;
  NormUrl: string;
  Url: TUrlParts;
begin
  Result := False;
  AParts := Default(TSourceUrlParts);
  AErrMsg := '';

  S := Trim(ARaw);
  // Drop query string and fragment ('#L10-L20' of a GitHub permalink)
  P := Pos('#', S);
  if P > 0 then
    S := Copy(S, 1, P - 1);
  P := Pos('?', S);
  if P > 0 then
    S := Copy(S, 1, P - 1);

  if (not TryParseUrl(S, Url)) or (Url.Scheme <> 'https') then
  begin
    AErrMsg := Format('Source URL `%s` must start with https://.', [ARaw]);
    Exit;
  end;
  if (Url.Host = '') or (Url.Path = '') then
  begin
    AErrMsg := Format('Source URL `%s` must include a host and a repository path.', [ARaw]);
    Exit;
  end;
  Host := Url.HostAndPort;
  if Url.UserInfo <> '' then
    Host := Url.UserInfo + '@' + Host; // NormalizeRemoteUrlBase rejects the credentials
  PathPart := Copy(Url.Path, 2, MaxInt);
  while (PathPart <> '') and (PathPart[Length(PathPart)] = '/') do
    Delete(PathPart, Length(PathPart), 1);

  Segs := SplitPathSegments(PathPart);
  RepoPath := '';
  IsTree := False;

  case TryParseGitHostWebUrl(Url.Host, Segs, RepoHost, RepoPath, AParts.RefAndPath, IsTree, HostErr) of
    WebUrlInvalid:
    begin
      AErrMsg := Format('Source URL `%s` %s.', [ARaw, HostErr]);
      Exit;
    end;
    WebUrlMatch:
    begin
      if RepoHost <> '' then
        Host := RepoHost;
    end;
  else
    RepoPath := PathPart;
  end;
  AParts.IsTree := IsTree;

  // '@<ref>' pins a plain repository URL
  if AParts.RefAndPath = '' then
  begin
    AtPos := LastDelimiter('@', RepoPath);
    if AtPos > 0 then
    begin
      AParts.ExplicitRef := Copy(RepoPath, AtPos + 1, MaxInt);
      RepoPath := Copy(RepoPath, 1, AtPos - 1);
      if AParts.ExplicitRef = '' then
      begin
        AErrMsg := Format('Source URL `%s` has an empty `@` reference.', [ARaw]);
        Exit;
      end;
    end;
  end;

  if not NormalizeRemoteUrlBase('https://' + Host + '/' + RepoPath, True, NormUrl, AErrMsg) then
    Exit;
  AParts.RepoUrl := NormUrl;
  Result := True;
end;

function TrySplitRefAndPath(const ARefAndPath: string; const ARefNames: array of string;
  ARequirePath: Boolean; out ARef, APath: string): Boolean;
var
  Segs: TStringArray;
  K, J, MaxK: Integer;
  Cand: string;
begin
  Result := False;
  ARef := '';
  APath := '';
  Segs := SplitPathSegments(ARefAndPath);
  if Length(Segs) = 0 then
    Exit;

  MaxK := Length(Segs);
  if ARequirePath then
    MaxK := Length(Segs) - 1;

  for K := MaxK downto 1 do
  begin
    Cand := JoinPathSegments(Segs, 0, K - 1);
    for J := 0 to High(ARefNames) do
      if ARefNames[J] = Cand then
      begin
        ARef := Cand;
        if K <= High(Segs) then
          APath := JoinPathSegments(Segs, K, High(Segs));
        Exit(True);
      end;
    if (K = 1) and IsHexCommitSpecifier(Cand) then
    begin
      ARef := Cand;
      if K <= High(Segs) then
        APath := JoinPathSegments(Segs, K, High(Segs));
      Exit(True);
    end;
  end;
end;

end.
