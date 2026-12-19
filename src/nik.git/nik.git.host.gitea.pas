unit nik.git.host.gitea;

interface

uses
  SysUtils, nik.git.host;

type
  { Gitea, Forgejo, and Codeberg ('codeberg.org', 'gitea.*', 'forgejo.*') host conventions: builds
    '/archive/<commit>.zip' commit archive URLs and registers itself on unit initialization. }
  TGiteaHost = class(TGitHost)
  public
    class function Name: string; override;
    class function MatchesHost(const Host: string): Boolean; override;
    class function BuildArchiveUrl(const Scheme, Host, PathPart, CommitOrPrefix: string): string; override;
    class function TryParseWebUrl(const Host: string; const Segs: TStringArray;
      out RepoHost, RepoPath, RefAndPath: string; out IsTree: Boolean;
      out ErrMsg: string): TWebUrlMatch; override;
  end;

implementation

class function TGiteaHost.Name: string;
begin
  Result := 'gitea';
end;

class function TGiteaHost.MatchesHost(const Host: string): Boolean;
begin
  Result := (Host = 'codeberg.org') or HostStartsWithLabel(Host, 'gitea') or
    HostStartsWithLabel(Host, 'forgejo');
end;

class function TGiteaHost.BuildArchiveUrl(const Scheme, Host, PathPart, CommitOrPrefix: string): string;
begin
  Result := Scheme + '://' + Host + PathPart + '/archive/' + CommitOrPrefix + '.zip';
end;

class function TGiteaHost.TryParseWebUrl(const Host: string; const Segs: TStringArray;
  out RepoHost, RepoPath, RefAndPath: string; out IsTree: Boolean; out ErrMsg: string): TWebUrlMatch;
begin
  Result := inherited TryParseWebUrl(Host, Segs, RepoHost, RepoPath, RefAndPath, IsTree, ErrMsg);
  // <owner>/<repo>/(src|raw)/(branch|tag|commit)/<ref>/<path>
  if MatchesHost(Host) and (Length(Segs) >= 5) and ((Segs[2] = 'src') or (Segs[2] = 'raw')) and
     ((Segs[3] = 'branch') or (Segs[3] = 'tag') or (Segs[3] = 'commit')) then
  begin
    RepoPath := Segs[0] + '/' + Segs[1];
    RefAndPath := JoinPathSegments(Segs, 4, High(Segs));
    Result := WebUrlMatch;
  end;
end;

initialization
  RegisterGitHost(TGiteaHost);

end.
