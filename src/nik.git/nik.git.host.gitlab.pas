unit nik.git.host.gitlab;

{$mode objfpc}{$H+}

interface

uses
  nik.git.host;

type
  { GitLab (gitlab.com and self-hosted 'gitlab.*' instances) host conventions: builds
    '/-/archive/<commit>/archive.zip' commit archive URLs and registers itself on unit initialization. }
  TGitLabHost = class(TGitHost)
  public
    class function Name: string; override;
    class function MatchesHost(const Host: string): Boolean; override;
    class function BuildArchiveUrl(const Scheme, Host, PathPart, CommitOrPrefix: string): string; override;
  end;

implementation

class function TGitLabHost.Name: string;
begin
  Result := 'gitlab';
end;

class function TGitLabHost.MatchesHost(const Host: string): Boolean;
begin
  Result := (Host = 'gitlab.com') or (Pos('gitlab.', Host) > 0);
end;

class function TGitLabHost.BuildArchiveUrl(const Scheme, Host, PathPart, CommitOrPrefix: string): string;
begin
  Result := Scheme + '://' + Host + PathPart + '/-/archive/' + CommitOrPrefix + '/archive.zip';
end;

initialization
  RegisterGitHost(TGitLabHost);

end.
