unit nik.git.host.github;

interface

uses
  SysUtils, nik.git.host;

type
  { GitHub (github.com) host conventions: builds '/archive/<commit>.zip' commit archive URLs and
    registers itself with nik.git.host on unit initialization. }
  TGitHubHost = class(TGitHost)
  public
    class function Name: string; override;
    class function MatchesHost(const Host: string): Boolean; override;
    class function BuildArchiveUrl(const Scheme, Host, PathPart, CommitOrPrefix: string): string; override;
    class function TryParseWebUrl(const Host: string; const Segs: TStringArray;
      out RepoHost, RepoPath, RefAndPath: string; out IsTree: Boolean;
      out ErrMsg: string): TWebUrlMatch; override;
  end;

implementation

class function TGitHubHost.Name: string;
begin
  Result := 'github';
end;

class function TGitHubHost.MatchesHost(const Host: string): Boolean;
begin
  Result := Host = 'github.com';
end;

class function TGitHubHost.BuildArchiveUrl(const Scheme, Host, PathPart, CommitOrPrefix: string): string;
begin
  Result := Scheme + '://' + Host + PathPart + '/archive/' + CommitOrPrefix + '.zip';
end;

class function TGitHubHost.TryParseWebUrl(const Host: string; const Segs: TStringArray;
  out RepoHost, RepoPath, RefAndPath: string; out IsTree: Boolean; out ErrMsg: string): TWebUrlMatch;
begin
  Result := inherited TryParseWebUrl(Host, Segs, RepoHost, RepoPath, RefAndPath, IsTree, ErrMsg);
  if Host = 'raw.githubusercontent.com' then
  begin
    // <owner>/<repo>/<ref>/<path>
    if Length(Segs) < 4 then
    begin
      ErrMsg := 'must look like https://raw.githubusercontent.com/<owner>/<repo>/<ref>/<path>';
      Exit(WebUrlInvalid);
    end;
    RepoHost := 'github.com';
    RepoPath := Segs[0] + '/' + Segs[1];
    RefAndPath := JoinPathSegments(Segs, 2, High(Segs));
    Exit(WebUrlMatch);
  end;
  // <owner>/<repo>/(blob|tree|raw)/<ref>/<path>
  if MatchesHost(Host) and (Length(Segs) >= 4) and
     ((Segs[2] = 'blob') or (Segs[2] = 'tree') or (Segs[2] = 'raw')) then
  begin
    RepoPath := Segs[0] + '/' + Segs[1];
    RefAndPath := JoinPathSegments(Segs, 3, High(Segs));
    IsTree := Segs[2] = 'tree';
    Result := WebUrlMatch;
  end;
end;

initialization
  RegisterGitHost(TGitHubHost);

end.
