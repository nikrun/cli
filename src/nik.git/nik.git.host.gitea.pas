unit nik.git.host.gitea;

interface

uses
  nik.git.host;

type
  { Gitea, Forgejo, and Codeberg ('codeberg.org', 'gitea.*', 'forgejo.*') host conventions: builds
    '/archive/<commit>.zip' commit archive URLs and registers itself on unit initialization. }
  TGiteaHost = class(TGitHost)
  public
    class function Name: string; override;
    class function MatchesHost(const Host: string): Boolean; override;
    class function BuildArchiveUrl(const Scheme, Host, PathPart, CommitOrPrefix: string): string; override;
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

initialization
  RegisterGitHost(TGiteaHost);

end.
