unit nik.git.repository.cli;

{ Sanitized git CLI transport: drops repo-local environment variables (so hooks cannot hijack nik's
  staging clone), runs git commands with timeouts, disambiguates abbreviated commit prefixes, and
  fetches a commit shallow or in full. }

interface

uses
  SysUtils, nik.archive;

{ The local path of a file:// repository, read as file:// archives are: percent escapes decoded, a host
  (file://server/share) as a network share. }
function ResolveFileUrlToGitPath(const NormRepoUrl: string): string;
{ Fetches the commit CommitOrPrefix of NormRepoUrl and puts its tree into StagingTreeDir as a host archive
  holds it: made by 'git archive' (export-ignore and export-subst applied, LF line endings) and unpacked
  with Extract, so a Git fetch and a host archive of the same commit give the same tree hash. }
procedure FetchGitViaCli(const NormRepoUrl, CommitOrPrefix, StagingTreeDir: string;
  Extract: TArchiveExtractor; out FullCommit40: string);

implementation

uses
  Classes, nik.types, nik.fs, nik.paths, nik.http, nik.process.runner, nik.process.git, nik.git;

function ResolveFileUrlToGitPath(const NormRepoUrl: string): string;
begin
  Result := NormRepoUrl;
  if not StartsWithIgnoreCase(NormRepoUrl, 'file://') then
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
    raise ENikError.CreateFmt('Commit `%s` not found in `%s`: %s', [Prefix, NormRepoUrl, Ran.StdErr]);
  Lines := TStringList.Create;
  try
    Lines.Text := Ran.StdOut;
    for I := 0 to Lines.Count - 1 do
    begin
      Candidate := LowerCase(Trim(Lines[I]));
      if not IsFullHexCommit(Candidate) then
        Continue;
      Ran := Git.CatFileType(WorkDir, Candidate);
      if (Ran.ExitCode <> 0) or (Trim(Ran.StdOut) <> 'commit') then
        Continue;
      if Result <> '' then
        raise ENikError.CreateFmt('Commit `%s` is ambiguous in `%s` (`%s`, `%s`, ...); pin more digits.',
          [Prefix, NormRepoUrl, Result, Candidate]);
      Result := Candidate;
    end;
  finally
    Lines.Free;
  end;
  if Result = '' then
    raise ENikError.CreateFmt('Commit `%s` not found in `%s`.', [Prefix, NormRepoUrl]);
end;

procedure FetchGitViaCli(const NormRepoUrl, CommitOrPrefix, StagingTreeDir: string;
  Extract: TArchiveExtractor; out FullCommit40: string);
var
  Git: TGitClient;
  FetchOpts: TGitFetchOptions;
  CloneOpts: TGitCloneOptions;
  Ran: TProcessOutput;
  Target, Commit, RepoDir, ZipPath: string;
  FetchOk: Boolean;
begin
  Target := ResolveFileUrlToGitPath(NormRepoUrl);
  // The repository and its archive lie beside the tree, never in it
  RepoDir := ExcludeTrailingPathDelimiter(StagingTreeDir) + '.repo';
  ZipPath := ExcludeTrailingPathDelimiter(StagingTreeDir) + '.git.zip';
  FetchOk := False;
  Git := TGitClient.Create;
  try
    EnsureDirExists(RepoDir);
    // A shallow fetch needs the full id: an abbreviated one would be taken as a branch or tag name.
    Commit := '';
    if Length(CommitOrPrefix) = 40 then
      if Git.Init(RepoDir, True).ExitCode = 0 then
      begin
        if Git.RemoteAdd(RepoDir, 'origin', Target).ExitCode = 0 then
        begin
          FetchOpts := Default(TGitFetchOptions);
          FetchOpts.Remote := 'origin';
          FetchOpts.RefSpec := CommitOrPrefix;
          FetchOpts.Depth := 1;
          if Git.Fetch(RepoDir, FetchOpts).ExitCode = 0 then
          begin
            Commit := LowerCase(CommitOrPrefix);
            FetchOk := True;
          end;
        end;
      end;

    if not FetchOk then
    begin
      DeleteDirectoryRecursive(RepoDir);
      EnsureDirExists(RepoDir);
      CloneOpts := Default(TGitCloneOptions);
      CloneOpts.Url := Target;
      CloneOpts.DestDir := RepoDir;
      CloneOpts.Quiet := True;
      CloneOpts.NoCheckout := True;
      Ran := Git.Clone(CloneOpts);
      if Ran.ExitCode <> 0 then
        raise ENikError.CreateFmt('Failed to clone Git dependency `%s`: %s', [NormRepoUrl, Ran.StdErr]);
      if Length(CommitOrPrefix) = 40 then
        Commit := LowerCase(CommitOrPrefix)
      else
        Commit := ResolveCommitPrefix(Git, RepoDir, NormRepoUrl, LowerCase(CommitOrPrefix));
    end;

    Ran := Git.RevParse(RepoDir, Commit + '^{commit}');
    if Ran.ExitCode <> 0 then
      raise ENikError.CreateFmt('Commit `%s` not found in `%s`: %s',
        [CommitOrPrefix, NormRepoUrl, Ran.StdErr]);

    FullCommit40 := LowerCase(Trim(Ran.StdOut));
    if not IsFullHexCommit(FullCommit40) then
      raise ENikError.CreateFmt('Unexpected commit hash `%s` resolved from `%s`.', [FullCommit40, NormRepoUrl]);
    if not StartsWithIgnoreCase(FullCommit40, CommitOrPrefix) then
      raise ENikError.CreateFmt('Commit `%s` of `%s` resolved to `%s`, which does not match the pin.',
        [CommitOrPrefix, NormRepoUrl, FullCommit40]);

    Ran := Git.Archive(RepoDir, FullCommit40, ZipPath);
    if Ran.ExitCode <> 0 then
      raise ENikError.CreateFmt('Failed to archive commit `%s` of `%s`: %s',
        [FullCommit40, NormRepoUrl, Ran.StdErr]);
    Extract(ZipPath, StagingTreeDir, False);
  finally
    Git.Free;
    DeleteDirectoryRecursive(RepoDir);
    if FileExists(ZipPath) then
      SysUtils.DeleteFile(ZipPath);
  end;
end;

end.
