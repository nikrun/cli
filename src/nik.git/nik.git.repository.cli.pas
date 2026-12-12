unit nik.git.repository.cli;

{$mode objfpc}{$H+}

{ Sanitized git CLI transport: drops repo-local environment variables (so hooks cannot hijack nik's
  staging clone), runs git commands with timeouts, disambiguates abbreviated commit prefixes, and
  performs shallow or full checkouts. }

interface

uses
  SysUtils;

function IsRepoLocalGitVariable(const EnvEntry: string): Boolean;
function RunGitCapture(const WorkDir: string; const Args: array of string;
  out StdOut, StdErr: string): Integer;
{ The local path of a file:// repository, read as file:// archives are: percent escapes decoded, a host
  (file://server/share) as a network share. }
function ResolveFileUrlToGitPath(const NormRepoUrl: string): string;
procedure FetchGitViaCli(const NormRepoUrl, CommitOrPrefix, StagingTreeDir: string;
  out FullCommit40: string);

implementation

uses
  Classes, nik.types, nik.fs, nik.paths, nik.http, nik.process.runner, nik.git;

// Variables that bind git to one repository ('git rev-parse --local-env-vars'). Inherited from a Git hook
// or alias they would make git act on the caller's repository instead of nik's staging directory.
const
  RepoLocalGitVariables: array[0..14] of string = (
    'GIT_ALTERNATE_OBJECT_DIRECTORIES', 'GIT_CONFIG', 'GIT_CONFIG_PARAMETERS', 'GIT_CONFIG_COUNT',
    'GIT_OBJECT_DIRECTORY', 'GIT_DIR', 'GIT_WORK_TREE', 'GIT_IMPLICIT_WORK_TREE', 'GIT_GRAFT_FILE',
    'GIT_INDEX_FILE', 'GIT_NO_REPLACE_OBJECTS', 'GIT_REPLACE_REF_BASE', 'GIT_PREFIX', 'GIT_SHALLOW_FILE',
    'GIT_COMMON_DIR');

function StartsWithCI(const Text, Prefix: string): Boolean;
begin
  Result := (Length(Text) >= Length(Prefix)) and
            SameText(Copy(Text, 1, Length(Prefix)), Prefix);
end;

function IsRepoLocalGitVariable(const EnvEntry: string): Boolean;
var
  EqPos, I: Integer;
  VarName: string;
begin
  Result := False;
  EqPos := Pos('=', EnvEntry);
  if EqPos <= 1 then
    Exit;
  VarName := Copy(EnvEntry, 1, EqPos - 1);
  for I := Low(RepoLocalGitVariables) to High(RepoLocalGitVariables) do
    {$IFDEF WINDOWS}
    if SameText(VarName, RepoLocalGitVariables[I]) then
    {$ELSE}
    if VarName = RepoLocalGitVariables[I] then
    {$ENDIF}
      Exit(True);
end;

function RunGitCapture(const WorkDir: string; const Args: array of string;
  out StdOut, StdErr: string): Integer;
const
  GitTimeoutMs = 30 * 60 * 1000;
var
  Runner: TProcessRunner;
  GitBin: string;
  Request: TProcessRequest;
  Ran: TProcessOutput;
  I, N: Integer;
begin
  StdOut := '';
  StdErr := '';
  Runner := ProcessRunner;
  GitBin := Runner.FindProgram('git');
  if GitBin = '' then
    raise ENikError.Create('Git executable not found in PATH (required for non-HTTP or custom Git servers).');

  Request := NewProcessRequest(GitBin, ['-c', 'core.autocrlf=false', '-c', 'credential.interactive=never']);
  AddProcessArguments(Request, Args);
  Request.WorkDir := WorkDir;

  // Copy the environment without repository bindings, and never prompt (GIT_TERMINAL_PROMPT=0)
  for I := 1 to GetEnvironmentVariableCount do
    if not IsRepoLocalGitVariable(GetEnvironmentString(I)) then
    begin
      N := Length(Request.Environment);
      SetLength(Request.Environment, N + 1);
      Request.Environment[N] := GetEnvironmentString(I);
    end;
  N := Length(Request.Environment);
  SetLength(Request.Environment, N + 1);
  Request.Environment[N] := 'GIT_TERMINAL_PROMPT=0';
  // Neither does ssh: a host key or password prompt fails instead of waiting. A command the user set
  // stays theirs.
  if (SysUtils.GetEnvironmentVariable('GIT_SSH_COMMAND') = '') and
     (SysUtils.GetEnvironmentVariable('GIT_SSH') = '') then
  begin
    SetLength(Request.Environment, N + 2);
    Request.Environment[N + 1] := 'GIT_SSH_COMMAND=ssh -o BatchMode=yes';
  end;
  // A clone or fetch that hangs (a stalled connection, a prompt nobody sees) ends after all
  Request.TimeoutMs := GitTimeoutMs;

  Ran := Runner.Run(Request);
  StdOut := Ran.StdOut;
  StdErr := Trim(Ran.StdErr);
  Result := Ran.ExitCode;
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
function ResolveCommitPrefix(const WorkDir, NormRepoUrl, Prefix: string): string;
var
  OutText, ErrText, Candidate, TypeText: string;
  Lines: TStringList;
  I: Integer;
begin
  Result := '';
  if RunGitCapture(WorkDir, ['rev-parse', '--disambiguate=' + Prefix], OutText, ErrText) <> 0 then
    raise ENikError.CreateFmt('Commit ''%s'' not found in ''%s'': %s', [Prefix, NormRepoUrl, ErrText]);
  Lines := TStringList.Create;
  try
    Lines.Text := OutText;
    for I := 0 to Lines.Count - 1 do
    begin
      Candidate := LowerCase(Trim(Lines[I]));
      if (Length(Candidate) <> 40) or (not IsHexCommitSpecifier(Candidate)) then
        Continue;
      if (RunGitCapture(WorkDir, ['cat-file', '-t', Candidate], TypeText, ErrText) <> 0) or
         (Trim(TypeText) <> 'commit') then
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
  Target, OutText, ErrText, Commit: string;
  FetchOk: Boolean;
begin
  Target := ResolveFileUrlToGitPath(NormRepoUrl);
  FetchOk := False;

  // A shallow fetch needs the full id: an abbreviated one would be taken as a branch or tag name.
  if Length(CommitOrPrefix) = 40 then
    if RunGitCapture(StagingTreeDir, ['init', '-q'], OutText, ErrText) = 0 then
    begin
      if RunGitCapture(StagingTreeDir, ['remote', 'add', 'origin', Target], OutText, ErrText) = 0 then
      begin
        if RunGitCapture(StagingTreeDir, ['fetch', '--depth', '1', 'origin', CommitOrPrefix], OutText, ErrText) = 0 then
        begin
          if RunGitCapture(StagingTreeDir, ['checkout', '-q', '--detach', 'FETCH_HEAD'], OutText, ErrText) = 0 then
            FetchOk := True;
        end;
      end;
    end;

  if not FetchOk then
  begin
    DeleteDirectoryRecursive(StagingTreeDir);
    EnsureDirExists(StagingTreeDir);
    if RunGitCapture('', ['clone', '-q', '--no-checkout', Target, StagingTreeDir], OutText, ErrText) <> 0 then
      raise ENikError.CreateFmt('Failed to clone Git dependency ''%s'': %s', [NormRepoUrl, ErrText]);
    if Length(CommitOrPrefix) = 40 then
      Commit := LowerCase(CommitOrPrefix)
    else
      Commit := ResolveCommitPrefix(StagingTreeDir, NormRepoUrl, LowerCase(CommitOrPrefix));
    if RunGitCapture(StagingTreeDir, ['checkout', '-q', '--detach', Commit], OutText, ErrText) <> 0 then
      raise ENikError.CreateFmt('Commit ''%s'' not found in ''%s'': %s', [CommitOrPrefix, NormRepoUrl, ErrText]);
  end;

  if RunGitCapture(StagingTreeDir, ['rev-parse', 'HEAD'], OutText, ErrText) <> 0 then
    raise ENikError.CreateFmt('Failed to resolve HEAD commit for ''%s'': %s', [NormRepoUrl, ErrText]);

  FullCommit40 := LowerCase(Trim(OutText));
  if (Length(FullCommit40) <> 40) or (not IsHexCommitSpecifier(FullCommit40)) then
    raise ENikError.CreateFmt('Unexpected commit hash ''%s'' resolved from ''%s''.', [FullCommit40, NormRepoUrl]);
  if not StartsWithCI(FullCommit40, CommitOrPrefix) then
    raise ENikError.CreateFmt('Commit ''%s'' of ''%s'' resolved to %s, which does not match the pin.',
      [CommitOrPrefix, NormRepoUrl, FullCommit40]);

  DeleteDirectoryRecursive(JoinPath(StagingTreeDir, '.git'));
end;

end.
