unit nik.git.host.gitlab;

interface

uses
  SysUtils, nik.git.host;

type
  { GitLab (gitlab.com and self-hosted 'gitlab.*' instances) host conventions: builds
    '/-/archive/<commit>/archive.zip' commit archive URLs and registers itself on unit initialization. }
  TGitLabHost = class(TGitHost)
  public
    class function Name: string; override;
    class function MatchesHost(const Host: string): Boolean; override;
    class function BuildArchiveUrl(const Scheme, Host, PathPart, CommitOrPrefix: string): string; override;
    class function TryParseWebUrl(const Host: string; const Segs: TStringArray;
      out RepoHost, RepoPath, RefAndPath: string; out IsTree: Boolean;
      out ErrMsg: string): TWebUrlMatch; override;
  end;

implementation

class function TGitLabHost.Name: string;
begin
  Result := 'gitlab';
end;

class function TGitLabHost.MatchesHost(const Host: string): Boolean;
begin
  Result := HostStartsWithLabel(Host, 'gitlab');
end;

class function TGitLabHost.BuildArchiveUrl(const Scheme, Host, PathPart, CommitOrPrefix: string): string;
begin
  Result := Scheme + '://' + Host + PathPart + '/-/archive/' + CommitOrPrefix + '/archive.zip';
end;

class function TGitLabHost.TryParseWebUrl(const Host: string; const Segs: TStringArray;
  out RepoHost, RepoPath, RefAndPath: string; out IsTree: Boolean; out ErrMsg: string): TWebUrlMatch;
var
  I, Marker: Integer;
begin
  Result := inherited TryParseWebUrl(Host, Segs, RepoHost, RepoPath, RefAndPath, IsTree, ErrMsg);
  if not MatchesHost(Host) then
    Exit;
  // <group>/<sub>/<repo>/-/(blob|tree|raw)/<ref>/<path>; the repository path may have any depth
  Marker := -1;
  for I := 0 to High(Segs) - 2 do
    if (Segs[I] = '-') and ((Segs[I + 1] = 'blob') or (Segs[I + 1] = 'tree') or (Segs[I + 1] = 'raw')) then
    begin
      Marker := I;
      Break;
    end;
  if Marker < 1 then
    Exit;
  RepoPath := JoinPathSegments(Segs, 0, Marker - 1);
  IsTree := Segs[Marker + 1] = 'tree';
  if Marker + 2 <= High(Segs) then
    RefAndPath := JoinPathSegments(Segs, Marker + 2, High(Segs));
  Result := WebUrlMatch;
end;

initialization
  RegisterGitHost(TGitLabHost);

end.
