unit nik.git.repository.cli;

{ Sanitized git CLI transport: drops repo-local environment variables (so hooks cannot hijack nik's
  staging clone), runs git commands with timeouts, disambiguates abbreviated commit prefixes, and
  performs shallow or full checkouts. }

interface

uses
  SysUtils;

{ The local path of a file:// repository, read as file:// archives are: percent escapes decoded, a host
  (file://server/share) as a network share. }
function ResolveFileUrlToGitPath(const NormRepoUrl: string): string;
procedure FetchGitViaCli(const NormRepoUrl, CommitOrPrefix, StagingTreeDir: string;
  out FullCommit40: string);

implementation

uses
  Classes, nik.types, nik.fs, nik.paths, nik.http, nik.process.runner, nik.process.git, nik.git;

function StartsWithCI(const Text, Prefix: string): Boolean;
begin
  Result := (Length(Text) >= Length(Prefix)) and
            SameText(Copy(Text, 1, Length(Prefix)), Prefix);
end;

function ResolveFileUrlToGitPath(const NormRepoUrl: string): string;
begin
  Result := NormRepoUrl;
  if not StartsWithCI(NormRepoUrl, 'file://') then
    Exit;
  TryResolveLocalFileUrl(NormRepoUrl, Result);
  if (not DirectoryExists(Result)) and DirectoryExists(Result + '.git') then
    Result := Result + '.git';
end;

// Full commit id of an abbreviated one, looked up among the objects of the clone in WorkDir. Unlike
// 'git checkout <prefix>' this never picks a branch or tag that happens to be named like the prefix.
function ResolveCommitPrefix(Git: TGitClient; const WorkDir, NormRepoUrl, Prefix: string): string;
var
  Ran: TProcessOutput;
  Candidate: string;
  Lines: TStringList;
  I: Integer;
begin
  Result := '';
  Ran := Git.RevParseDisambiguate(WorkDir, Prefix);
  if Ran.ExitCode <> 0 then
    raise ENikError.CreateFmt('Commit ''%s'' not found in ''%s'': %s', [Prefix, NormRepoUrl, Ran.StdErr]);
  Lines := TStringList.Create;
  try
    Lines.Text := Ran.StdOut;
    for I := 0 to Lines.Count - 1 do
    begin
      Candidate := LowerCase(Trim(Lines[I]));
      if (Length(Candidate) <> 40) or (not IsHexCommitSpecifier(Candidate)) then
        Continue;
      Ran := Git.CatFileType(WorkDir, Candidate);
      if (Ran.ExitCode <> 0) or (Trim(Ran.StdOut) <> 'commit') then
        Continue;
      if Result <> '' then
        raise ENikError.CreateFmt('Commit ''%s'' is ambiguous in ''%s'' (%s, %s, ...); pin more digits.',
          [Prefix, NormRepoUrl, Result, Candidate]);
      Result := Candidate;
    end;
  finally
    Lines.Free;
  end;
  if Result = '' then
    raise ENikError.CreateFmt('Commit ''%s'' not found in ''%s''.', [Prefix, NormRepoUrl]);
end;

procedure FetchGitViaCli(const NormRepoUrl, CommitOrPrefix, StagingTreeDir: string;
  out FullCommit40: string);
var
  Git: TGitClient;
  FetchOpts: TGitFetchOptions;
  CloneOpts: TGitCloneOptions;
  CheckoutOpts: TGitCheckoutOptions;
  Ran: TProcessOutput;
  Target, Commit: string;
  FetchOk: Boolean;
begin
  Target := ResolveFileUrlToGitPath(NormRepoUrl);
  FetchOk := False;
  Git := TGitClient.Create;
  try
    // A shallow fetch needs the full id: an abbreviated one would be taken as a branch or tag name.
    if Length(CommitOrPrefix) = 40 then
      if Git.Init(StagingTreeDir, True).ExitCode = 0 then
      begin
        if Git.RemoteAdd(StagingTreeDir, 'origin', Target).ExitCode = 0 then
        begin
          FetchOpts := Default(TGitFetchOptions);
          FetchOpts.Remote := 'origin';
          FetchOpts.RefSpec := CommitOrPrefix;
          FetchOpts.Depth := 1;
          if Git.Fetch(StagingTreeDir, FetchOpts).ExitCode = 0 then
          begin
            CheckoutOpts := Default(TGitCheckoutOptions);
            CheckoutOpts.Ref := 'FETCH_HEAD';
            CheckoutOpts.Quiet := True;
            CheckoutOpts.Detach := True;
            if Git.Checkout(StagingTreeDir, CheckoutOpts).ExitCode = 0 then
              FetchOk := True;
          end;
        end;
      end;

    if not FetchOk then
    begin
      DeleteDirectoryRecursive(StagingTreeDir);
      EnsureDirExists(StagingTreeDir);
      CloneOpts := Default(TGitCloneOptions);
      CloneOpts.Url := Target;
      CloneOpts.DestDir := StagingTreeDir;
      CloneOpts.Quiet := True;
      CloneOpts.NoCheckout := True;
      Ran := Git.Clone(CloneOpts);
      if Ran.ExitCode <> 0 then
        raise ENikError.CreateFmt('Failed to clone Git dependency ''%s'': %s', [NormRepoUrl, Ran.StdErr]);
      if Length(CommitOrPrefix) = 40 then
        Commit := LowerCase(CommitOrPrefix)
      else
        Commit := ResolveCommitPrefix(Git, StagingTreeDir, NormRepoUrl, LowerCase(CommitOrPrefix));
      CheckoutOpts := Default(TGitCheckoutOptions);
      CheckoutOpts.Ref := Commit;
      CheckoutOpts.Quiet := True;
      CheckoutOpts.Detach := True;
      Ran := Git.Checkout(StagingTreeDir, CheckoutOpts);
      if Ran.ExitCode <> 0 then
        raise ENikError.CreateFmt('Commit ''%s'' not found in ''%s'': %s', [CommitOrPrefix, NormRepoUrl, Ran.StdErr]);
    end;

    Ran := Git.RevParse(StagingTreeDir, 'HEAD');
    if Ran.ExitCode <> 0 then
      raise ENikError.CreateFmt('Failed to resolve HEAD commit for ''%s'': %s', [NormRepoUrl, Ran.StdErr]);

    FullCommit40 := LowerCase(Trim(Ran.StdOut));
    if (Length(FullCommit40) <> 40) or (not IsHexCommitSpecifier(FullCommit40)) then
      raise ENikError.CreateFmt('Unexpected commit hash ''%s'' resolved from ''%s''.', [FullCommit40, NormRepoUrl]);
    if not StartsWithCI(FullCommit40, CommitOrPrefix) then
      raise ENikError.CreateFmt('Commit ''%s'' of ''%s'' resolved to %s, which does not match the pin.',
        [CommitOrPrefix, NormRepoUrl, FullCommit40]);

    DeleteDirectoryRecursive(JoinPath(StagingTreeDir, '.git'));
  finally
    Git.Free;
  end;
end;

end.
