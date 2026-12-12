unit nik.git.host.github;

{$mode objfpc}{$H+}

interface

uses
  nik.git.host;

type
  { GitHub (github.com) host conventions: builds '/archive/<commit>.zip' commit archive URLs and
    registers itself with nik.git.host on unit initialization. }
  TGitHubHost = class(TGitHost)
  public
    class function Name: string; override;
    class function MatchesHost(const Host: string): Boolean; override;
    class function BuildArchiveUrl(const Scheme, Host, PathPart, CommitOrPrefix: string): string; override;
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

initialization
  RegisterGitHost(TGitHubHost);

end.
